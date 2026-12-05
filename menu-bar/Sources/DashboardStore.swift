//
//  DashboardStore.swift
//  Agent Bridge menu-bar app
//
//  State behind the dashboard window. It adds nothing that runs on its own:
//  no daemon, no second state store, no background polling while the window
//  is closed or hidden.
//
//  Where each part comes from:
//    * Devices + Codex inbox   → the SAME StatusStore probes the menu uses
//                                 (`status --json`, `codex status --json`).
//    * History                 → ActivityLogReader over this Mac's unified log,
//                                 re-read only when the file's size/date change.
//    * Versions                → `agent-bridge version` on the installed CLI and
//                                 on the copy bundled in the app (read-only).
//    * Local facts             → cheap existence/size checks (no file contents).
//
//  Refresh policy (visible-only, bounded):
//    window shown / becomes key → probes refresh unless a cycle just finished
//                                 (StatusStore.reopenGap), log re-read if changed,
//                                 versions checked at most every 10 minutes
//    every 5 s while visible    → relative times tick; the log's size/date are
//                                 compared every 15 s and re-read only on change
//    every 30 s while KEY       → device/Codex probes (StatusStore cadence, timed
//                                 from the previous cycle's finish). A window
//                                 left open behind other apps doesn't keep
//                                 probing peers over SSH.
//    window closed / minimised /
//    fully hidden               → timer stops; nothing runs
//    Refresh button / ⌘R        → everything now
//

import AppKit
import Combine
import Foundation

/// Pages of the dashboard, in sidebar order.
enum DashboardSection: String, CaseIterable, Identifiable, Hashable {
    case overview, devices, messages, commands, codex, diagnostics, features

    var id: String { rawValue }
}

@MainActor
final class DashboardStore: ObservableObject {
    // MARK: Tunables

    static let tickInterval: TimeInterval = 5
    static let logCheckInterval: TimeInterval = 15
    static let versionRecheckInterval: TimeInterval = 600
    static let versionTimeout: TimeInterval = 10
    /// nonisolated: also read by the nonisolated `parseVersion`.
    nonisolated static let versionOutputCap = 4_096

    // MARK: Navigation (owned here so the menu and keyboard shortcuts can drive it)

    @Published var selection: DashboardSection? = .overview
    struct CodexFocus: Equatable {
        let section: CodexInboxSection
        // Repeating the same menu click should scroll back after manual scrolling.
        let id = UUID()
    }

    @Published private(set) var codexFocus: CodexFocus?
    /// Device highlighted on the Devices page.
    @Published var selectedDevice: String?
    /// Device the Messages/Commands pages are narrowed to (from a device page).
    @Published var deviceFilter: String?
    /// Messages page search text. Kept here (not in the page) so the Codex
    /// page can open Messages already searched for one task.
    @Published var messageSearch = ""

    // MARK: Data

    /// Bumped on every StatusStore change so SwiftUI re-reads `status`.
    @Published private(set) var statusRevision = 0
    @Published private(set) var history: ActivityHistory?
    @Published private(set) var historyLoading = false
    @Published private(set) var versions = Versions()
    @Published private(set) var facts = LocalFacts()
    /// Drives relative times ("2 minutes ago") while the window is visible.
    @Published private(set) var now = Date()

    let status: StatusStore

    // MARK: Types

    enum VersionState: Equatable {
        case notChecked
        case checking
        case version(String)
        /// The command ran but didn't print a version we recognise.
        case unrecognised
        case failed(CLIFailure)
        /// There is no such executable (bare build / CLI not installed).
        case absent
    }

    struct Versions: Equatable {
        var installedCLI: VersionState = .notChecked
        var bundledProbe: VersionState = .notChecked
        var checkedAt: Date?
    }

    /// Facts read from file metadata only. Nothing here opens a file.
    struct LocalFacts: Equatable {
        struct FileFacts: Equatable {
            let size: UInt64
            let modified: Date?
        }
        var logsFolderExists = false
        var learningsStore: FileFacts?
        var theFleetFound = false
        var loginItem: LoginItem.State = .unavailable
    }

    // MARK: Private state

    private let historyQueue = DispatchQueue(label: "com.ethansk.agent-bridge.activity-log", qos: .utility)
    private var lastSignature: ActivityLogReader.Signature?
    private var lastLogCheck: Date?
    private var tickTimer: Timer?
    private var windowVisible = false
    private var windowKey = false
    private var installedVersionRun: CLIProcessRun?
    private var bundledVersionRun: CLIProcessRun?

    init(status: StatusStore) {
        self.status = status
        status.observe { [weak self] in
            self?.statusRevision &+= 1
        }
    }

    // MARK: Window lifecycle (called by DashboardWindowController)

    /// The window was shown or brought back (open, reopen, de-minimise).
    func windowWillAppear() {
        now = Date()
        refreshFacts()
        status.refreshOnOpen()
        reloadHistory(force: false)
        refreshVersions(force: false)
    }

    /// Visibility = on screen and not minimised/occluded; key = focused.
    func windowStateChanged(visible: Bool, key: Bool) {
        let becameVisible = visible && !windowVisible
        let becameKey = key && !windowKey
        windowVisible = visible
        windowKey = key
        if becameVisible || becameKey {
            now = Date()
            if becameKey { status.refreshOnOpen() }
            reloadHistory(force: false)
        }
        updateTimer()
    }

    // MARK: Refresh

    /// Refresh button / ⌘R: everything now.
    func refreshAll() {
        now = Date()
        refreshFacts()
        status.refreshNow()
        reloadHistory(force: true)
        refreshVersions(force: true)
    }

    var isRefreshing: Bool { status.isRefreshing || historyLoading }

    private func updateTimer() {
        guard windowVisible else {
            tickTimer?.invalidate()
            tickTimer = nil
            return
        }
        guard tickTimer == nil else { return }
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            // Timer blocks run on the main run loop; hop explicitly for the
            // compiler's sake.
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = 1
        // `.common` so the tick keeps running while a table is being scrolled
        // or a menu is tracking.
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func tick() {
        guard windowVisible else { return }
        now = Date()
        if windowKey {
            status.refreshIfDue()
        }
        if let last = lastLogCheck, now.timeIntervalSince(last) < Self.logCheckInterval { return }
        reloadHistory(force: false)
    }

    // MARK: Activity log

    /// Re-reads the log on a background queue when it changed (or `force`).
    /// The read is bounded (see ActivityLogReader) and never writes anything.
    func reloadHistory(force: Bool) {
        // Repeated refresh clicks coalesce into the read already under way.
        guard !historyLoading else { return }
        let reader = ActivityLogReader(fileURL: BridgePaths.unifiedLog)
        lastLogCheck = Date()
        let signature = reader.signature()
        if !force, history != nil, signature == lastSignature { return }
        historyLoading = true
        // Weak: a closed-and-released store doesn't need the result.
        historyQueue.async { [weak self] in
            let result = reader.read()
            Task { @MainActor in
                guard let self else { return }
                self.history = result
                self.lastSignature = signature
                self.historyLoading = false
            }
        }
    }

    // MARK: Versions

    private func refreshVersions(force: Bool) {
        if !force, let checked = versions.checkedAt,
           Date().timeIntervalSince(checked) < Self.versionRecheckInterval {
            return
        }
        guard installedVersionRun == nil, bundledVersionRun == nil else { return }
        versions.checkedAt = Date()
        let environment = CLILocator.childEnvironment()
        let home = FileManager.default.homeDirectoryForCurrentUser

        if let installed = CLILocator.locate() {
            versions.installedCLI = .checking
            installedVersionRun = runVersion(installed, environment: environment, home: home) { [weak self] state in
                self?.versions.installedCLI = state
                self?.installedVersionRun = nil
            }
        } else {
            versions.installedCLI = .absent
        }

        if let bundled = CLILocator.bundledStatusProbe() {
            versions.bundledProbe = .checking
            bundledVersionRun = runVersion(bundled, environment: environment, home: home) { [weak self] state in
                self?.versions.bundledProbe = state
                self?.bundledVersionRun = nil
            }
        } else {
            versions.bundledProbe = .absent
        }
    }

    /// `agent-bridge version` prints `agent-bridge <version>`. It reads no
    /// config and contacts nothing; bounded like every other CLI run.
    private func runVersion(
        _ cli: URL, environment: [String: String], home: URL,
        completion: @escaping @MainActor (VersionState) -> Void
    ) -> CLIProcessRun {
        let run = CLIProcessRun(
            executable: cli,
            arguments: ["version"],
            environment: environment,
            workingDirectory: home,
            timeout: Self.versionTimeout,
            maxOutputBytes: Self.versionOutputCap
        ) { result in
            let state: VersionState
            switch result {
            case .success(let data):
                state = Self.parseVersion(data).map { .version($0) } ?? .unrecognised
            case .failure(let failure):
                state = .failed(failure)
            }
            Task { @MainActor in completion(state) }
        }
        run.start()
        return run
    }

    /// Accepts exactly `agent-bridge <version>` (one line). Anything else is
    /// "unrecognised"; the raw output is never kept or shown.
    nonisolated static func parseVersion(_ data: Data) -> String? {
        guard data.count <= versionOutputCap,
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.hasPrefix("agent-bridge "), !text.contains("\n") else { return nil }
        return AppIdentity.cleanVersion(String(text.dropFirst("agent-bridge ".count)))
    }

    // MARK: Local facts

    private func refreshFacts() {
        let fileManager = FileManager.default
        var facts = LocalFacts()
        facts.logsFolderExists = BridgePaths.logsAvailable
        if let attributes = try? fileManager.attributesOfItem(atPath: BridgePaths.learningsStore.path),
           (attributes[.type] as? FileAttributeType) == .typeRegular {
            facts.learningsStore = .init(
                size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
                modified: attributes[.modificationDate] as? Date
            )
        }
        facts.theFleetFound = Self.locateTheFleet() != nil
        facts.loginItem = LoginItem.state
        self.facts = facts
    }

    /// `agent-bridge fleet` runs `$THE_FLEET_BIN` or `the-fleet` from PATH.
    /// Look the same way through the app's search folders (an app opened
    /// from Finder doesn't inherit the shell's PATH, so "not found" here can
    /// also mean "installed somewhere unusual" — the copy says so).
    private static func locateTheFleet() -> URL? {
        if let override = ProcessInfo.processInfo.environment["THE_FLEET_BIN"], override.hasPrefix("/") {
            let url = URL(fileURLWithPath: override)
            if CLILocator.isRunnableFile(url) { return url }
        }
        for directory in CLILocator.searchDirectories() {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("the-fleet")
            if CLILocator.isRunnableFile(candidate) { return candidate }
        }
        return nil
    }

    // MARK: Navigation helpers

    func show(_ section: DashboardSection) {
        if codexFocus != nil { codexFocus = nil }
        if selection != section { selection = section }
    }

    func showStatusDestination(_ destination: StatusDestination) {
        switch destination {
        case .devices:
            selectedDevice = nil
            show(.devices)
        case .device(let name):
            showDevice(name)
        case .codex(let section):
            codexFocus = CodexFocus(section: section)
            selection = .codex
        }
    }

    func showDevice(_ name: String) {
        selectedDevice = name
        show(.devices)
    }

    /// Opens Messages or Commands narrowed to one device.
    func show(_ section: DashboardSection, forDevice name: String?) {
        deviceFilter = name
        show(section)
    }
}

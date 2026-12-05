//
//  StatusStore.swift
//  Agent Bridge menu-bar app
//
//  Owns the two read-only probes and decides when they run.
//
//  Refresh policy (no permanent background polling):
//    * When the menu opens: refresh, unless a cycle finished in the last few
//      seconds (opening/closing quickly shouldn't re-probe every peer).
//    * While the menu stays open: refresh every `visibleRefreshInterval`,
//      measured from when the previous cycle *finished*, so a slow cycle
//      (several unreachable peers) never turns into back-to-back probing.
//    * "Refresh" in the menu: refresh now.
//    * Menu closed: nothing is scheduled. A cycle already running is allowed
//      to finish (it is time-bounded) and its result is kept for next open.
//
//  Overlap rule: one cycle at a time. A cycle runs the device probe and the
//  Codex probe side by side (at most one process each) and new requests are
//  ignored until both have reported back.
//
//  Data rule: the last good snapshot of each probe is kept until a newer good
//  one replaces it. A failed refresh records *why* next to the old data; it
//  never blanks it, and it never turns into "unreachable".
//
//  Shared by the menu and the dashboard window: both trigger the same cycle
//  (so a window open next to the menu never doubles the probes) and both
//  listen through `observe(_:)`. The dashboard adds its own visible-only
//  cadence on top (see DashboardStore).
//

import Foundation

@MainActor
final class StatusStore {
    /// State of one probe as the menu sees it.
    struct Probe<Value: Equatable>: Equatable {
        /// Last successfully parsed snapshot, kept across failed refreshes.
        var value: Value?
        /// When `value` was captured.
        var valueAt: Date?
        /// Why the most recent attempt failed; nil when it succeeded.
        var failure: CLIFailure?
        /// A process for this probe is running right now.
        var inFlight = false
    }

    // MARK: Tunables

    /// Cadence while the menu is open.
    static let visibleRefreshInterval: TimeInterval = 30
    /// Reopening within this window after a finished cycle reuses its result.
    static let reopenGap: TimeInterval = 5
    /// Older data is shown as "last known" rather than current.
    nonisolated static let staleAfter: TimeInterval = 75
    /// `codex status` only reads local files, but Node start-up plus scanning
    /// ~/.codex/sessions for rollouts can take a few seconds on a busy Mac.
    static let codexTimeout: TimeInterval = 30
    static let deviceOutputCap = 1 << 20  // 1 MiB
    static let codexOutputCap = 4 << 20   // 4 MiB (one entry per bound task)

    // MARK: State

    private(set) var devices = Probe<DeviceSnapshot>()
    private(set) var codex = Probe<CodexSummary>()
    /// Per-task detail for the dashboard, parsed from the same bytes as
    /// `codex.value` and replaced at the same moment (nil until the first
    /// good snapshot, kept across failed refreshes like `codex.value`).
    private(set) var codexDetails: CodexDetails?
    private(set) var lastCycleFinishedAt: Date?

    /// Which CLI copy answered the last device check (diagnostics only).
    enum DeviceProbeSource: Equatable {
        /// The copy bundled inside the app (scripts/build-menu-bar.sh).
        case bundled
        /// The installed `agent-bridge` found on disk.
        case installed
    }
    private(set) var deviceProbeSource: DeviceProbeSource?

    /// Listeners called on the main actor after any state change (the menu
    /// re-renders; the dashboard republishes). Registered for the app's life.
    private var observers: [() -> Void] = []

    func observe(_ observer: @escaping () -> Void) {
        observers.append(observer)
    }

    private func notifyObservers() {
        for observer in observers { observer() }
    }

    private var deviceRun: CLIProcessRun?
    private var codexRun: CLIProcessRun?

    var isRefreshing: Bool { devices.inFlight || codex.inFlight }

    // MARK: Triggers

    func refreshOnOpen() { refresh(minimumGap: Self.reopenGap) }
    func refreshIfDue() { refresh(minimumGap: Self.visibleRefreshInterval) }
    func refreshNow() { refresh(minimumGap: 0) }

    /// Stops running probes; used when the app quits.
    func cancelAll() {
        deviceRun?.terminateNow()
        codexRun?.terminateNow()
    }

    // MARK: Cycle

    private func refresh(minimumGap: TimeInterval) {
        guard !isRefreshing else { return }
        let now = Date()
        if let finished = lastCycleFinishedAt, now.timeIntervalSince(finished) < minimumGap {
            return
        }

        // Re-resolved every cycle so installing (or removing) the CLI is
        // picked up without restarting the app. Devices prefer the copy
        // bundled in the app (see CLILocator.bundledStatusProbe); the Codex
        // inbox needs the installed CLI. A probe with no CLI records
        // `.notFound` without starting anything.
        let installedCLI = CLILocator.locate()
        let bundledProbe = CLILocator.bundledStatusProbe()
        let deviceCLI = bundledProbe ?? installedCLI
        let environment = CLILocator.childEnvironment()
        let home = FileManager.default.homeDirectoryForCurrentUser
        deviceProbeSource = bundledProbe != nil ? .bundled : (installedCLI != nil ? .installed : nil)

        if let deviceCLI {
            startDeviceProbe(cli: deviceCLI, environment: environment, home: home)
        } else {
            devices.failure = .notFound
        }
        if let installedCLI {
            startCodexProbe(cli: installedCLI, environment: environment, home: home)
        } else {
            codex.failure = .notFound
        }

        if !isRefreshing {
            // Neither probe could start; the cycle is already over.
            lastCycleFinishedAt = now
        }
        notifyObservers()
    }

    private func startDeviceProbe(cli: URL, environment: [String: String], home: URL) {
        devices.inFlight = true
        let deviceRun = CLIProcessRun(
            executable: cli,
            arguments: ["status", "--json"],
            environment: environment,
            workingDirectory: home,
            timeout: deviceTimeout(),
            maxOutputBytes: Self.deviceOutputCap
        ) { result in
            // Completion arrives on the run's private queue; hop to the main
            // actor. Main-actor jobs ride the main dispatch queue, which keeps
            // being serviced while the menu is open (event-tracking run loop
            // mode), so results appear live in an open menu.
            // The store lives for the whole app, so a strong capture is fine;
            // the run drops this closure as soon as it has called it.
            Task { @MainActor in self.finishDevices(result) }
        }
        self.deviceRun = deviceRun
        deviceRun.start()
    }

    private func startCodexProbe(cli: URL, environment: [String: String], home: URL) {
        codex.inFlight = true
        let codexRun = CLIProcessRun(
            executable: cli,
            arguments: ["codex", "status", "--json"],
            environment: environment,
            workingDirectory: home,
            timeout: Self.codexTimeout,
            maxOutputBytes: Self.codexOutputCap
        ) { result in
            Task { @MainActor in self.finishCodex(result) }
        }
        self.codexRun = codexRun
        codexRun.start()
    }

    /// Each peer check has a 10-second SSH connect timeout. The JSON mode
    /// checks up to 8 peers at a time, but this deadline assumes the slower
    /// one-at-a-time worst case so it also holds for other CLI builds. Scaled
    /// from the last known peer count (a small fleet before the first answer)
    /// and capped at three minutes.
    private func deviceTimeout() -> TimeInterval {
        let peers = (devices.value?.devices.count ?? 4) + (devices.value?.hiddenDeviceCount ?? 0)
        return min(180, 20 + Double(peers) * 12)
    }

    private func finishDevices(_ result: Result<Data, CLIFailure>) {
        deviceRun = nil
        devices.inFlight = false
        switch result {
        case .success(let data):
            if let snapshot = DeviceSnapshot.parse(data) {
                devices.value = snapshot
                devices.valueAt = Date()
                devices.failure = nil
            } else {
                devices.failure = .invalidOutput
            }
        case .failure(let failure):
            devices.failure = failure
        }
        cycleStepFinished()
    }

    private func finishCodex(_ result: Result<Data, CLIFailure>) {
        codexRun = nil
        codex.inFlight = false
        switch result {
        case .success(let data):
            if let summary = CodexSummary.parse(data) {
                codex.value = summary
                codex.valueAt = Date()
                codex.failure = nil
                // Same bytes, richer view for the dashboard. Replaced together
                // with the summary so the two never describe different
                // snapshots (nil if the detail parse ever disagrees).
                codexDetails = CodexDetails.parse(data)
            } else {
                codex.failure = .invalidOutput
            }
        case .failure(let failure):
            codex.failure = failure
        }
        cycleStepFinished()
    }

    private func cycleStepFinished() {
        if !isRefreshing {
            lastCycleFinishedAt = Date()
        }
        notifyObservers()
    }
}

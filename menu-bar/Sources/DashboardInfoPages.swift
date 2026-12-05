//
//  DashboardInfoPages.swift
//  Agent Bridge menu-bar app
//
//  Diagnostics and Features: the "this Mac" pages.
//
//  Diagnostics answers "is the app itself healthy, and what can it see?":
//  app + CLI versions, which program ran the live checks and how they went,
//  the receivers' last recorded start/stop, and exactly how much of the
//  activity log was read. Everything is metadata — no log lines, no output.
//
//  Features lists everything Agent Bridge does (from the CLI's own command
//  list and the READMEs), where each shows up in this window, and how to use
//  the rest: copyable commands and links to the public documentation. Copying
//  a command runs nothing; there are no buttons here that send, pair, run or
//  change settings on another Mac.
//

import AppKit
import SwiftUI

// MARK: - Diagnostics

struct DiagnosticsPage: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        VStack(spacing: 0) {
            DashboardPageHeader(title: DashCopy.title(.diagnostics), subtitle: store.liveFreshness, store: store)
            Divider()
            Form {
                appSection
                liveChecksSection
                receiversSection
                logSection
                coverageSection
            }
            .formStyle(.grouped)
        }
    }

    // MARK: This app

    private var appSection: some View {
        Section(DashCopy.thisApp) {
            FactRow(DashCopy.name, AppIdentity.name())
            FactRow(DashCopy.versionLabel, AppIdentity.version() ?? DashCopy.notInBundle,
                    muted: AppIdentity.version() == nil)
            if let build = AppIdentity.build() {
                FactRow(DashCopy.build, build)
            }
            FactRow(DashCopy.macOS, ProcessInfo.processInfo.operatingSystemVersionString)
            LabeledContent(Copy.openAtLogin) {
                HStack(spacing: 8) {
                    Text(DashCopy.loginItemState(store.facts.loginItem))
                        .foregroundStyle(.secondary)
                    if store.facts.loginItem != .unavailable {
                        Button(Copy.openLoginItemsSettings) { LoginItem.openSystemSettings() }
                    }
                }
            }
        }
    }

    // MARK: Live checks

    private var liveChecksSection: some View {
        Section {
            FactRow(DashCopy.lastCheck, store.liveFreshness)
            FactRow(DashCopy.deviceCheckUses, DashCopy.probeSource(store.status.deviceProbeSource))
            FactRow(DashCopy.deviceCheck, checkResult(store.status.devices))
            FactRow(DashCopy.codexCheck, checkResult(store.status.codex))
            FactRow(DashCopy.installedCommandVersion, DashCopy.versionState(store.versions.installedCLI))
            FactRow(DashCopy.bundledHelperVersion, DashCopy.versionState(store.versions.bundledProbe))
            if let details = store.status.codexDetails {
                FactRow(DashCopy.codexReceiverInstalled, details.receiverVersion ?? DashCopy.notReported,
                        muted: details.receiverVersion == nil)
                FactRow(DashCopy.codexReceiverRunning, details.serviceVersion ?? DashCopy.notRunningOrNotReported,
                        muted: details.serviceVersion == nil)
            }
        } header: {
            sectionHeader(DashCopy.liveChecks, .live)
        } footer: {
            Text(DashCopy.liveChecksFooter)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func checkResult<Value>(_ probe: StatusStore.Probe<Value>) -> String {
        if probe.inFlight { return Copy.checking }
        if let failure = probe.failure { return Copy.failureReason(failure) }
        if probe.value != nil { return DashCopy.checkWorked }
        return Copy.notCheckedYet
    }

    // MARK: Receivers

    private var receiversSection: some View {
        Section {
            receiverRow(DashCopy.claudeCodeReceiver,
                        latest([.receiverLeaseAcquired, .receiverLeaseLost, .receiverStopped]))
            receiverRow(DashCopy.claudeCodePlugin, latest([.mcpServerReady]))
            receiverRow(DashCopy.codexService,
                        latest([.codexServiceStarted, .codexServiceStopped,
                                .codexServiceBlockedTeardown, .codexServiceBlockedLease]))
            receiverRow(DashCopy.chime, latest([.chimeStarted, .chimeStopped]))
            LabeledContent(DashCopy.openClaw) {
                Text(DashCopy.openClawNotInLog)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            sectionHeader(DashCopy.receivers, .log)
        } footer: {
            Text(DashCopy.receiversFooter)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Newest recorded event among `kinds` (lifecycle events only).
    private func latest(_ kinds: [ActivityEvent.Kind]) -> ActivityEvent? {
        kinds.compactMap { store.history?.latestByKind[$0] }.max { $0.date < $1.date }
    }

    private func receiverRow(_ label: String, _ event: ActivityEvent?) -> some View {
        LabeledContent(label) {
            if let event {
                let presentation = DashboardPresenter.presentation(event)
                VStack(alignment: .trailing, spacing: 2) {
                    StatusLabel(presentation)
                    Text([MenuPresenter.relative(event.date, now: store.now), event.target, presentation.detail]
                            .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(store.history == nil ? store.historyFreshness : DashCopy.notRecordedInWindow)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Activity log

    private var logSection: some View {
        Section {
            if let history = store.history {
                let coverage = history.coverage
                if coverage.fileExists {
                    FactRow(DashCopy.fileSize, DashboardFormat.bytes(coverage.fileSize))
                    if let modified = coverage.modifiedAt {
                        FactRow(DashCopy.lastWritten, MenuPresenter.relative(modified, now: store.now))
                    }
                    FactRow(DashCopy.amountRead, coverage.readWholeFile
                            ? DashCopy.readWholeFile
                            : DashCopy.readTail(DashboardFormat.bytes(UInt64(coverage.bytesRead)),
                                                DashboardFormat.bytes(coverage.fileSize)))
                    FactRow(DashCopy.covers, coverageWindow(coverage))
                    FactRow(DashCopy.linesExamined, "\(coverage.linesExamined)")
                    FactRow(DashCopy.recognisedSteps, "\(coverage.recognisedEvents)")
                    FactRow(DashCopy.otherEntries, "\(coverage.otherEvents)", muted: true)
                    if coverage.unreadableLines > 0 {
                        FactRow(DashCopy.unreadableLines, "\(coverage.unreadableLines)")
                    }
                    if coverage.eventsBeyondCap > 0 {
                        FactRow(DashCopy.notListed, DashCopy.olderThanNewest(coverage.eventsBeyondCap, ActivityLogReader.defaultMaxEvents))
                    }
                    if coverage.rotatedFileExists {
                        FactRow(DashCopy.olderFile, DashCopy.olderFileRead(DashboardFormat.bytes(UInt64(coverage.rotatedBytesRead))),
                                muted: coverage.rotatedBytesRead == 0)
                    }
                    FactRow(DashCopy.byProgram, componentBreakdown(coverage))
                } else {
                    FactRow(DashCopy.fileSize, DashCopy.noLogYet, muted: true)
                }
            } else {
                FactRow(DashCopy.status, store.historyFreshness, muted: true)
            }
            HStack {
                Button(Copy.showLogs) { BridgePaths.revealLogsInFinder() }
                    .disabled(!store.facts.logsFolderExists)
                Spacer()
            }
        } header: {
            sectionHeader(DashCopy.activityLog, .log)
        }
    }

    private func coverageWindow(_ coverage: LogCoverage) -> String {
        guard let start = coverage.windowStart, let end = coverage.windowEnd else { return DashCopy.noDatedEntries }
        return DashboardFormat.time(start, now: store.now) + " – " + DashboardFormat.time(end, now: store.now)
    }

    private func componentBreakdown(_ coverage: LogCoverage) -> String {
        let parts = ActivityEvent.Component.allCases.compactMap { component -> String? in
            guard let count = coverage.linesByComponent[component], count > 0 else { return nil }
            return "\(DashCopy.componentName(component)) \(count)"
        }
        return parts.isEmpty ? DashCopy.none : parts.joined(separator: " · ")
    }

    // MARK: Coverage

    private var coverageSection: some View {
        Section(DashCopy.whatThisWindowSees) {
            ForEach(DashCopy.coveragePoints, id: \.self) { point in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").accessibilityHidden(true)
                    Text(point).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func sectionHeader(_ title: String, _ source: SourceTag.Kind) -> some View {
        HStack {
            Text(title)
            Spacer()
            SourceTag(kind: source)
        }
    }
}

// MARK: - Features

/// One Agent Bridge capability: what it is, where this window shows it, and
/// how to use it (copyable commands + public documentation).
struct FeatureInfo: Identifiable {
    let id: String
    let symbol: String
    let title: String
    let summary: String
    var shownIn: DashboardSection?
    var commands: [String] = []
    var docPath: String?
    /// Facts computed from the live checks / log / file metadata.
    var facts: [String] = []
}

struct FeaturesPage: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        VStack(spacing: 0) {
            DashboardPageHeader(title: DashCopy.title(.features), subtitle: DashCopy.featuresSubtitle, store: store)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12, alignment: .top)],
                          alignment: .leading, spacing: 12) {
                    ForEach(features) { feature in
                        FeatureCard(feature: feature) { section in store.show(section, forDevice: nil) }
                    }
                }
                .padding(16)
            }
        }
    }

    private var features: [FeatureInfo] {
        let totals = store.history?.coverage.fileExists == true ? store.history?.totalsInWindow : nil
        let devices = store.status.devices.value
        let codex = store.status.codex.value
        let D = DashCopy.self

        var list: [FeatureInfo] = []

        list.append(FeatureInfo(
            id: "pairing", symbol: "desktopcomputer", title: D.featurePairing, summary: D.featurePairingSummary,
            shownIn: .devices,
            commands: ["agent-bridge list", "agent-bridge status", "agent-bridge setup", "agent-bridge pair"],
            docPath: "#readme",
            facts: devices.map { snapshot in
                [D.pairedCount(snapshot.pairedDevices.count)] + (
                    snapshot.hiddenDeviceCount > 0 ? [D.uncheckedRouteCount(snapshot.hiddenDeviceCount)] : []
                )
            } ?? []
        ))
        list.append(FeatureInfo(
            id: "messages", symbol: "arrow.left.arrow.right", title: D.featureMessages, summary: D.featureMessagesSummary,
            shownIn: .messages,
            commands: ["agent-bridge relay-expand <id>"],
            docPath: "/blob/main/docs/named-target-routing.md",
            facts: totals.map { [D.messagesInLog(written: $0.writtenToPeers + $0.writtenLocally, received: $0.received + $0.codexClaimed)] } ?? []
        ))
        list.append(FeatureInfo(
            id: "codex", symbol: "tray", title: D.featureCodex, summary: D.featureCodexSummary,
            shownIn: .codex,
            commands: ["agent-bridge codex bind", "agent-bridge codex status", "agent-bridge codex doctor"],
            docPath: "/tree/main/codex-channel#readme",
            facts: codex.map { [Copy.tasksConnected($0.connectedTasks)] } ?? []
        ))
        list.append(FeatureInfo(
            id: "run", symbol: "terminal", title: D.featureRun, summary: D.featureRunSummary,
            shownIn: .commands,
            commands: ["agent-bridge run <machine> \"<command>\""],
            docPath: "#readme",
            facts: totals.map { [D.commandsInLog($0.commandsRun)] } ?? []
        ))
        list.append(FeatureInfo(
            id: "control", symbol: "slider.horizontal.3", title: D.featureControl, summary: D.featureControlSummary,
            commands: ["agent-bridge control <machine> <adapter>"],
            docPath: "/tree/main/codex-channel#readme",
            facts: [D.notShownHere]
        ))
        list.append(FeatureInfo(
            id: "notify", symbol: "bell", title: D.featureNotify, summary: D.featureNotifySummary,
            commands: ["agent-bridge notify --local --title \"Test\" --message \"Hello\""],
            docPath: "#readme",
            facts: totals.map { [D.notificationsInLog($0.notifications, failed: $0.notificationFailures)] } ?? []
        ))
        var learningsFacts: [String] = []
        if let learnings = store.facts.learningsStore {
            learningsFacts.append(D.learningsStoreFact(DashboardFormat.bytes(learnings.size),
                                                       learnings.modified.map { MenuPresenter.relative($0, now: store.now) }))
        } else {
            learningsFacts.append(D.learningsStoreMissing)
        }
        if let totals { learningsFacts.append(D.learningsInLog(recorded: totals.learningsRecorded, syncs: totals.learningsSyncs)) }
        list.append(FeatureInfo(
            id: "learnings", symbol: "lightbulb", title: D.featureLearnings, summary: D.featureLearningsSummary,
            commands: ["agent-bridge learnings list", "agent-bridge learnings search <keyword>"],
            docPath: "#readme",
            facts: learningsFacts
        ))
        let chime = [ActivityEvent.Kind.chimeStarted, .chimeStopped]
            .compactMap { store.history?.latestByKind[$0] }.max { $0.date < $1.date }
        list.append(FeatureInfo(
            id: "chime", symbol: "bell.and.waves.left.and.right", title: D.featureChime, summary: D.featureChimeSummary,
            commands: ["agent-bridge chime status"],
            docPath: "/blob/main/docs/agent-bridge-chime-design.md",
            facts: chime.map { [DashboardPresenter.presentation($0).step + " · " + MenuPresenter.relative($0.date, now: store.now)] }
                ?? [D.chimeNotInWindow]
        ))
        list.append(FeatureInfo(
            id: "updates", symbol: "arrow.down.circle", title: D.featureUpdates, summary: D.featureUpdatesSummary,
            shownIn: .diagnostics,
            commands: ["agent-bridge version", "agent-bridge plugin-registry-rewire"],
            docPath: "/blob/main/docs/auto-update.md",
            facts: [D.installedVersionFact(DashCopy.versionState(store.versions.installedCLI))]
        ))
        list.append(FeatureInfo(
            id: "fleet", symbol: "server.rack", title: D.featureFleet, summary: D.featureFleetSummary,
            commands: ["agent-bridge fleet"],
            facts: [store.facts.theFleetFound ? D.fleetFound : D.fleetNotFound]
        ))
        list.append(FeatureInfo(
            id: "harnesses", symbol: "puzzlepiece.extension", title: D.featureHarnesses, summary: D.featureHarnessesSummary,
            shownIn: .diagnostics,
            docPath: "/tree/main/openclaw-channel#readme"
        ))
        return list
    }
}

struct FeatureCard: View {
    let feature: FeatureInfo
    let open: (DashboardSection) -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(feature.summary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(feature.facts, id: \.self) { fact in
                    Label(fact, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !feature.commands.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(feature.commands, id: \.self) { CommandChip(command: $0) }
                    }
                }
                HStack(spacing: 12) {
                    if let section = feature.shownIn {
                        Button(DashCopy.opens(DashCopy.title(section))) { open(section) }
                    }
                    if let path = feature.docPath, let url = URL(string: DashCopy.repositoryURL + path) {
                        Link(DashCopy.documentation, destination: url)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            Label(feature.title, systemImage: feature.symbol)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

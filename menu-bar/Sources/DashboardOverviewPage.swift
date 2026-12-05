//
//  DashboardOverviewPage.swift
//  Agent Bridge menu-bar app
//
//  Overview: the "how is everything?" page.
//
//    1. Four tiles: devices reachable + Codex inbox (LIVE checks), messages
//       and remote commands in the last 24 hours (this Mac's LOG).
//    2. Needs attention: problems from the live checks first, then recent
//       failures from the log; each opens the page that explains it.
//    3. Recent activity: the newest recorded steps.
//    4. One line saying exactly what the history covers.
//

import SwiftUI

struct OverviewPage: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                tiles
                attention
                recentActivity
                coverageNote
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            DashboardPageHeader(title: DashCopy.title(.overview), subtitle: subtitle, store: store)
                .background(.bar)
        }
    }

    private var subtitle: String {
        if let local = store.status.devices.value?.localName {
            return DashCopy.thisMacNamed(DeviceLabels.current.displayName(for: local)) + " · " + store.liveFreshness
        }
        return store.liveFreshness
    }

    // MARK: Tiles

    private var tiles: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 2),
                  alignment: .leading, spacing: 12) {
            GroupBox { devicesTile } label: { tileLabel(DashCopy.title(.devices), .live) }
            GroupBox { codexTile } label: { tileLabel(DashCopy.title(.codex), .live) }
            GroupBox { messagesTile } label: { tileLabel(DashCopy.title(.messages), .log) }
            GroupBox { commandsTile } label: { tileLabel(DashCopy.title(.commands), .log) }
        }
    }

    private func tileLabel(_ title: String, _ source: SourceTag.Kind) -> some View {
        HStack {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            SourceTag(kind: source)
        }
    }

    private var devicesTile: some View {
        let probe = store.status.devices
        return Group {
            if let snapshot = probe.value {
                let devices = snapshot.pairedDevices
                let reachable = devices.filter { $0.reachability == .reachable }.count
                let allReachable = reachable == devices.count && snapshot.hiddenDeviceCount == 0
                let freshness = probe.failure.map { DashCopy.lastKnownBecause(Copy.failureReason($0)) } ?? store.liveFreshness
                let detail = snapshot.hiddenDeviceCount > 0
                    ? freshness + " · " + DashCopy.uncheckedRouteCount(snapshot.hiddenDeviceCount)
                    : freshness
                StatTile(
                    value: DashCopy.countOf(reachable, devices.count),
                    caption: DashCopy.devicesReachable,
                    detail: detail,
                    symbol: allReachable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                    tone: probe.failure != nil ? .muted : (allReachable ? .good : .warning)
                )
            } else {
                StatTile(
                    value: DashCopy.noValue,
                    caption: probe.inFlight ? Copy.checkingDevices : Copy.devicesUnavailable,
                    detail: probe.failure.map(Copy.failureReason)
                )
            }
        }
        .padding(4)
    }

    private var codexTile: some View {
        let probe = store.status.codex
        return Group {
            if let summary = probe.value {
                StatTile(
                    value: "\(summary.totalWaiting)",
                    caption: DashCopy.waitingInCodexInbox,
                    detail: summary.connectedTasks == 0
                        ? Copy.noTasksConnected
                        : Copy.tasksConnected(summary.connectedTasks)
                            + (summary.staged > 0 ? " · " + Copy.beingDelivered(summary.staged) : ""),
                    symbol: summary.totalWaiting == 0 ? "tray" : "tray.full",
                    tone: probe.failure != nil ? .muted : .neutral
                )
            } else {
                StatTile(
                    value: DashCopy.noValue,
                    caption: probe.inFlight ? Copy.checkingCodex : Copy.codexUnavailable,
                    detail: probe.failure.map(Copy.failureReason)
                )
            }
        }
        .padding(4)
    }

    private var messagesTile: some View {
        Group {
            if let totals = recentTotals {
                StatTile(
                    value: "\(totals.writtenToPeers + totals.writtenLocally)",
                    caption: DashCopy.messagesWritten24h,
                    detail: DashCopy.messagesTileDetail(
                        received: totals.received + totals.codexClaimed,
                        failed: totals.sendFailures
                    ),
                    symbol: "arrow.left.arrow.right",
                    tone: totals.sendFailures > 0 ? .warning : .neutral
                )
            } else {
                StatTile(value: DashCopy.noValue, caption: DashCopy.messagesWritten24h,
                         detail: store.historyFreshness)
            }
        }
        .padding(4)
    }

    private var commandsTile: some View {
        Group {
            if let totals = recentTotals {
                StatTile(
                    value: "\(totals.commandsRun)",
                    caption: DashCopy.commandsRun24h,
                    detail: DashCopy.commandsTileDetail(
                        succeeded: totals.commandsSucceeded,
                        nonZero: totals.commandsNonZero,
                        couldNotRun: totals.commandsCouldNotRun
                    ),
                    symbol: "terminal",
                    tone: totals.commandsCouldNotRun > 0 ? .warning : .neutral
                )
            } else {
                StatTile(value: DashCopy.noValue, caption: DashCopy.commandsRun24h,
                         detail: store.historyFreshness)
            }
        }
        .padding(4)
    }

    /// Last-24-hour totals, or nil when there's no log to count from (so the
    /// tiles say "—" instead of a misleading 0).
    private var recentTotals: ActivityTotals? {
        guard let history = store.history, history.coverage.fileExists else { return nil }
        return history.totalsLast24Hours
    }

    // MARK: Needs attention

    private var attentionItems: [DashboardPresenter.AttentionItem] {
        DashboardPresenter.attention(
            devices: store.status.devices, codex: store.status.codex,
            details: store.status.codexDetails, history: store.history, now: store.now
        )
    }

    private var attention: some View {
        DashboardBox(title: DashCopy.needsAttention) {
            let items = attentionItems
            if items.isEmpty {
                StatusLabel(DashCopy.nothingNeedsAttention, symbol: "checkmark.circle.fill", tone: .good)
                Text(DashCopy.nothingNeedsAttentionDetail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items) { item in
                    Button {
                        if let device = item.device {
                            store.showDevice(device)
                        } else {
                            store.show(item.destination)
                        }
                    } label: {
                        attentionRow(item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(DashCopy.opens(DashCopy.title(item.destination)))
                    if item.id != items.last?.id { Divider() }
                }
            }
        }
    }

    private func attentionRow(_ item: DashboardPresenter.AttentionItem) -> some View {
        let symbol: String
        let tone: StatusRow.Tone
        switch item.severity {
        case .problem: symbol = "xmark.octagon.fill"; tone = .bad
        case .warning: symbol = "exclamationmark.triangle.fill"; tone = .warning
        case .info: symbol = "info.circle"; tone = .neutral
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tone.color)
                .frame(width: 18)
                .accessibilityLabel(DashCopy.severity(item.severity))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if let detail = item.detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: Recent activity

    /// Newest steps worth a person's attention (receiver start/stop chatter
    /// is on the Diagnostics page instead).
    private var recentEvents: [ActivityEvent] {
        guard let history = store.history else { return [] }
        var picked: [ActivityEvent] = []
        for event in history.events {
            switch event.kind.category {
            case .receiver, .chime, .check:
                continue
            default:
                picked.append(event)
            }
            if picked.count == 10 { break }
        }
        return picked
    }

    private var recentActivity: some View {
        DashboardBox(title: DashCopy.recentActivity, source: .log) {
            let events = recentEvents
            if events.isEmpty {
                Text(store.history == nil ? store.historyFreshness : DashCopy.noRecentActivity)
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(events) { event in
                        GridRow {
                            Text(DashboardFormat.time(event.date, now: store.now))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            StatusLabel(DashboardPresenter.presentation(event))
                            Text(event.peer.map(DeviceLabels.current.displayName) ?? event.codexAlias ?? "")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                HStack {
                    Button(DashCopy.showAllMessages) { store.show(.messages, forDevice: nil) }
                    Button(DashCopy.showAllCommands) { store.show(.commands, forDevice: nil) }
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: Coverage

    private var coverageNote: some View {
        Text(DashCopy.overviewCoverage)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

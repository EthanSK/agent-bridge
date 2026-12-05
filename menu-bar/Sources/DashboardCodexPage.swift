//
//  DashboardCodexPage.swift
//  Agent Bridge menu-bar app
//
//  Codex Inbox: the Codex receiver on this Mac, from the SAME
//  `agent-bridge codex status --json` probe the menu uses (no extra process).
//
//    Receiver      running / not running / blocked, the running service's
//                  version vs. the installed receiver's version
//    Totals        waiting, being delivered, tasks connected/paused,
//                  undeliverable messages, messages for unconnected tasks
//    Tasks         one row per connected Codex task: queue, whether its
//                  thread was found, last activity, delivery policy, retry
//    Recent        the newest Codex delivery steps from this Mac's log
//
//  What is deliberately NOT read from the probe: thread ids, working
//  folders, file paths, lease/teardown details, raw retry errors. Fixing
//  things stays in the CLI (`codex doctor`), offered as copyable commands.
//

import SwiftUI

struct CodexPage: View {
    @ObservedObject var store: DashboardStore
    @State private var selectedTask: CodexDetails.Binding.ID?

    var body: some View {
        VStack(spacing: 0) {
            DashboardPageHeader(title: DashCopy.title(.codex), subtitle: subtitle, store: store)
            Divider()
            content
        }
    }

    private var subtitle: String {
        let probe = store.status.codex
        if let failure = probe.failure, probe.value != nil {
            return DashCopy.lastKnownBecause(Copy.failureReason(failure))
        }
        return store.liveFreshness
    }

    @ViewBuilder
    private var content: some View {
        let probe = store.status.codex
        if probe.value == nil {
            if let failure = probe.failure {
                if failure == .notFound {
                    EmptyStateView(symbol: "exclamationmark.triangle", title: DashCopy.attentionCLIMissing,
                                   detail: DashCopy.attentionCLIMissingDetail)
                } else {
                    EmptyStateView(symbol: "exclamationmark.triangle", title: Copy.codexUnavailable,
                                   detail: Copy.failureReason(failure))
                }
            } else {
                EmptyStateView(symbol: "ellipsis.circle", title: Copy.checkingCodex)
            }
        } else {
            VSplitView {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .top, spacing: 12) {
                                destination(.receiver) { receiverBox }
                                destination(.inbox) { totalsBox }
                            }
                            destination(.delivery) { deliveryBox }
                            tasksBox
                            if let unbound = store.status.codexDetails?.unbound, !unbound.isEmpty {
                                unboundBox(unbound)
                            }
                            recentBox
                            toolsBox
                        }
                        .padding(16)
                    }
                    .task(id: store.codexFocus) {
                        guard let focus = store.codexFocus else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(focus.section, anchor: .top)
                    }
                }
                .frame(minHeight: 260, idealHeight: 420)
                taskInspector
                    .frame(minHeight: 140, idealHeight: 200)
            }
        }
    }

    private func destination<Content: View>(_ section: CodexInboxSection,
                                           @ViewBuilder content: () -> Content) -> some View {
        content()
            .overlay {
                if store.codexFocus?.section == section {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .id(section)
    }

    // MARK: Receiver

    private var receiverBox: some View {
        DashboardBox(title: DashCopy.codexReceiver, source: .live) {
            if let summary = store.status.codex.value {
                if let row = MenuPresenter.codexReceiverRow(store.status.codex, now: store.now) {
                    StatusRowView(row: row)
                }
                if let details = store.status.codexDetails {
                    FactRow(DashCopy.serviceState, DashCopy.serviceDetail(details.service))
                    FactRow(DashCopy.runningVersion, details.serviceVersion ?? DashCopy.notReported,
                            muted: details.serviceVersion == nil)
                    FactRow(DashCopy.installedVersion, details.receiverVersion ?? DashCopy.notReported,
                            muted: details.receiverVersion == nil)
                    if details.serviceVersionDiffers {
                        StatusLabel(DashCopy.versionsDiffer, symbol: "info.circle", tone: .warning)
                        Text(DashCopy.attentionCodexVersionDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if summary.service == .running {
                    Text(DashCopy.detailsUnavailable)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Totals

    private var totalsBox: some View {
        DashboardBox(title: DashCopy.inboxNow, source: .live) {
            if let summary = store.status.codex.value {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        StatTile(value: "\(summary.totalWaiting)", caption: DashCopy.waitingForTasks)
                        StatTile(value: "\(summary.staged)", caption: DashCopy.beingDeliveredNow)
                    }
                    GridRow {
                        StatTile(value: "\(summary.connectedTasks)", caption: DashCopy.tasksConnectedCaption,
                                 detail: summary.pausedTasks > 0 ? Copy.tasksPaused(summary.pausedTasks) : nil)
                            .gridCellColumns(2)
                    }
                }
            }
        }
    }

    private var deliveryBox: some View {
        DashboardBox(title: DashCopy.deliveries, source: .live) {
            if let row = MenuPresenter.codexDeliveryRow(store.status.codex, now: store.now) {
                StatusRowView(row: row)
            }
        }
    }

    // MARK: Tasks

    private var bindings: [CodexDetails.Binding] {
        store.status.codexDetails?.bindings ?? []
    }

    private var tasksBox: some View {
        DashboardBox(title: DashCopy.connectedTasks, source: .live) {
            let bindings = self.bindings
            if store.status.codexDetails == nil {
                Text(DashCopy.detailsUnavailable)
                    .foregroundStyle(.secondary)
            } else if bindings.isEmpty {
                Text(Copy.noTasksConnected)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(DashCopy.connectFromTask)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    CommandChip(command: "agent-bridge codex bind")
                }
            } else {
                Table(bindings, selection: $selectedTask) {
                    TableColumn(DashCopy.columnTask) { binding in
                        Text(binding.alias)
                    }
                    .width(min: 120, ideal: 180)
                    TableColumn(DashCopy.columnStatus) { binding in
                        StatusLabel(DashboardPresenter.taskState(binding))
                    }
                    .width(min: 130, ideal: 170)
                    TableColumn(DashCopy.columnWaiting) { binding in
                        Text("\(binding.waiting)").monospacedDigit()
                    }
                    .width(min: 50, ideal: 70)
                    TableColumn(DashCopy.columnDelivering) { binding in
                        Text("\(binding.staged)").monospacedDigit()
                    }
                    .width(min: 60, ideal: 80)
                    TableColumn(DashCopy.columnLastActive) { binding in
                        Text(binding.threadLastActive.map { MenuPresenter.relative($0, now: store.now) } ?? DashCopy.notReported)
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 100, ideal: 130)
                }
                // A Table inside a ScrollView needs a fixed height: up to 8
                // rows are shown; more scroll inside the table.
                .frame(height: CGFloat(min(bindings.count, 8)) * 26 + 34)
                .accessibilityLabel(DashCopy.connectedTasks)
                if let hidden = store.status.codexDetails?.hiddenBindingCount, hidden > 0 {
                    Text(DashCopy.moreTasks(hidden))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var taskInspector: some View {
        if let id = selectedTask, let binding = bindings.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(binding.alias)
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        StatusLabel(DashboardPresenter.taskState(binding))
                    }
                    HStack(alignment: .top, spacing: 12) {
                        DashboardBox(title: DashCopy.taskDetails, source: .live) {
                            FactRow(DashCopy.columnTarget, binding.target)
                            FactRow(DashCopy.deliveries, binding.enabled ? DashCopy.on : DashCopy.paused)
                            FactRow(DashCopy.columnWaiting, "\(binding.waiting)")
                            FactRow(DashCopy.columnDelivering, "\(binding.staged)")
                            FactRow(DashCopy.threadFound, binding.threadFound.map { $0 ? DashCopy.yes : DashCopy.no } ?? DashCopy.notReported,
                                    muted: binding.threadFound == nil)
                            FactRow(DashCopy.columnLastActive,
                                    binding.threadLastActive.map(DashboardFormat.fullTime) ?? DashCopy.notReported,
                                    muted: binding.threadLastActive == nil)
                            FactRow(DashCopy.connectedSince,
                                    binding.bindingUpdatedAt.map(DashboardFormat.fullTime) ?? DashCopy.notReported,
                                    muted: binding.bindingUpdatedAt == nil)
                        }
                        DashboardBox(title: DashCopy.deliveryPolicy, source: .live) {
                            FactRow(DashCopy.steering, binding.steering.map { $0 ? DashCopy.on : DashCopy.off } ?? DashCopy.notReported,
                                    muted: binding.steering == nil)
                            FactRow(DashCopy.sandbox, binding.sandbox.map(DashCopy.sandboxName) ?? DashCopy.notReported,
                                    muted: binding.sandbox == nil)
                            FactRow(DashCopy.approvals, binding.approvals.map(DashCopy.approvalsName) ?? DashCopy.notReported,
                                    muted: binding.approvals == nil)
                            if let retry = binding.retry {
                                Divider()
                                FactRow(DashCopy.retrying, DashCopy.retryPhase(retry.phase))
                                if let attempts = retry.attempts { FactRow(DashCopy.attemptsLabel, "\(attempts)") }
                                if let at = retry.retryAt { FactRow(DashCopy.nextTry, DashboardFormat.time(at, now: store.now)) }
                                if let cause = retry.cause { FactRow(DashCopy.cause, DashCopy.retryCause(cause)) }
                                if retry.unreadable { Text(DashCopy.retryUnreadable).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    // Opens Messages searched for this task's alias (the
                    // search also matches recorded Codex task names).
                    Button(DashCopy.showTaskMessages) {
                        store.messageSearch = binding.alias
                        store.show(.messages, forDevice: nil)
                    }
                }
                .padding(16)
            }
        } else {
            EmptyStateView(symbol: "sidebar.squares.right", title: DashCopy.selectTask, detail: DashCopy.selectTaskDetail)
        }
    }

    // MARK: Unconnected inboxes

    private func unboundBox(_ unbound: [CodexDetails.UnboundInbox]) -> some View {
        DashboardBox(title: DashCopy.unconnectedInboxes, source: .live) {
            ForEach(unbound) { inbox in
                LabeledContent(inbox.alias) {
                    Text(Copy.waiting(inbox.waiting)).monospacedDigit()
                }
            }
            Text(DashCopy.attentionUnboundDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Recent deliveries

    private var recentCodexEvents: [ActivityEvent] {
        guard let history = store.history else { return [] }
        return Array(history.events.lazy.filter { $0.component == .codexChannel && $0.kind.isMessage }.prefix(12))
    }

    private var recentBox: some View {
        DashboardBox(title: DashCopy.recentDeliveries, source: .log) {
            let events = recentCodexEvents
            if events.isEmpty {
                Text(store.history == nil ? store.historyFreshness : DashCopy.noCodexDeliveries)
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(events) { event in
                        GridRow {
                            Text(DashboardFormat.time(event.date, now: store.now))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            StatusLabel(DashboardPresenter.presentation(event))
                            Text(event.codexAlias ?? event.target ?? "")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Button(DashCopy.showAllMessages) { store.show(.messages, forDevice: nil) }
            }
        }
    }

    // MARK: Tools

    private var toolsBox: some View {
        DashboardBox(title: DashCopy.fixFromTerminal) {
            Text(DashCopy.codexToolsNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                CommandChip(command: "agent-bridge codex doctor")
                CommandChip(command: "agent-bridge codex status")
            }
        }
    }
}

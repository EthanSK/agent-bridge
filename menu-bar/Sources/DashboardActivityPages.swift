//
//  DashboardActivityPages.swift
//  Agent Bridge menu-bar app
//
//  Messages and Remote Commands: history read from THIS Mac's unified log.
//
//  Messages
//    Each row is one recorded step (sending, retrying, written to the other
//    Mac's inbox, failed, arrived here, handed to Claude Code, delivered to
//    a Codex task, …). Selecting a row shows every step this Mac recorded for
//    the same message id. Steps that happened on the other Mac are in that
//    Mac's own log, which this app doesn't read — the inspector says so
//    rather than implying "written to its inbox" means "processed".
//
//  Remote Commands
//    `agent-bridge run` (Terminal) and the agents' bridge_run_command tool.
//    Start and result are joined only when both carry the same recorded
//    operation id; older records stay as separate rows and say so. The
//    command's text and output are never read, so they can't be shown.
//
//  Neither page can send, resend or run anything.
//

import SwiftUI

// MARK: - Messages

struct MessagesPage: View {
    @ObservedObject var store: DashboardStore
    @State private var scope: DashboardPresenter.MessageScope = .all
    @State private var selectedEvent: ActivityEvent.ID?

    var body: some View {
        VStack(spacing: 0) {
            DashboardPageHeader(title: DashCopy.title(.messages), subtitle: store.historyFreshness, store: store)
            filterBar
            Divider()
            content
        }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            Picker(DashCopy.show, selection: $scope) {
                ForEach(DashboardPresenter.MessageScope.allCases) { scope in
                    Text(DashCopy.scopeName(scope)).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 340)
            .accessibilityLabel(DashCopy.show)
            if let device = store.deviceFilter {
                DeviceFilterToken(name: DeviceLabels.current.displayName(for: device)) { store.deviceFilter = nil }
            }
            Spacer()
            FilterField(prompt: DashCopy.searchMessages, text: $store.messageSearch)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var events: [ActivityEvent] {
        guard let history = store.history else { return [] }
        return DashboardPresenter.messageEvents(history.events, scope: scope, device: store.deviceFilter,
                                               search: store.messageSearch)
    }

    @ViewBuilder
    private var content: some View {
        let events = self.events
        if store.history == nil {
            EmptyStateView(symbol: "doc.text", title: store.historyFreshness)
        } else if store.history?.coverage.fileExists == false {
            EmptyStateView(symbol: "doc.text", title: DashCopy.noLogYet, detail: DashCopy.noLogYetDetail)
        } else if events.isEmpty {
            EmptyStateView(symbol: "tray", title: DashCopy.noMessagesMatch,
                           detail: DashCopy.noMessagesMatchDetail)
        } else {
            VSplitView {
                table(events)
                    .frame(minHeight: 150, idealHeight: 300)
                inspector
                    .frame(minHeight: 160, idealHeight: 260)
            }
        }
    }

    private func table(_ events: [ActivityEvent]) -> some View {
        Table(events, selection: $selectedEvent) {
            TableColumn(DashCopy.columnTime) { event in
                Text(DashboardFormat.time(event.date, now: store.now))
                    .monospacedDigit()
            }
            .width(min: 80, ideal: 110)
            TableColumn(DashCopy.columnStep) { event in
                StatusLabel(DashboardPresenter.presentation(event))
            }
            .width(min: 170, ideal: 230)
            TableColumn(DashCopy.columnDevice) { event in
                Text(event.peer.map(DeviceLabels.current.displayName) ?? "")
            }
            .width(min: 90, ideal: 130)
            TableColumn(DashCopy.columnTarget) { event in
                Text(event.target ?? event.codexAlias.map { "codex/" + $0 } ?? "")
                    .foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 160)
            TableColumn(DashCopy.columnMessageID) { event in
                Text(event.messageID.map(DashboardFormat.shortID) ?? "")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 140)
        }
        .accessibilityLabel(DashCopy.title(.messages))
    }

    @ViewBuilder
    private var inspector: some View {
        if let id = selectedEvent, let event = store.history?.events.first(where: { $0.id == id }) {
            MessageInspector(event: event, history: store.history, now: store.now) { device in
                store.showDevice(device)
            }
        } else {
            EmptyStateView(symbol: "sidebar.squares.right", title: DashCopy.selectMessage,
                           detail: DashCopy.selectMessageDetail)
        }
    }
}

/// Details of one recorded step, plus every step this Mac recorded for the
/// same message id (matched by id only, never by time).
struct MessageInspector: View {
    let event: ActivityEvent
    let history: ActivityHistory?
    let now: Date
    let openDevice: (String) -> Void

    var body: some View {
        let presentation = DashboardPresenter.presentation(event)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    StatusLabel(presentation)
                        .font(.title3.weight(.semibold))
                    Spacer()
                    if let peer = event.peer {
                        Button(DashCopy.openDevice(DeviceLabels.current.displayName(for: peer))) { openDevice(peer) }
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    DashboardBox(title: DashCopy.stepDetails, source: .log) {
                        facts(presentation)
                    }
                    DashboardBox(title: DashCopy.timelineTitle, source: .log) {
                        timeline
                    }
                }
                Text(DashCopy.messageBodyNotShown)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func facts(_ presentation: EventPresentation) -> some View {
        FactRow(DashCopy.when, DashboardFormat.fullTime(event.date))
        if let direction = DashboardPresenter.direction(event) {
            FactRow(DashCopy.direction, direction)
        }
        if let peer = event.peer { FactRow(DashCopy.columnDevice, DeviceLabels.current.displayName(for: peer)) }
        if let target = event.target { FactRow(DashCopy.columnTarget, target) }
        if let alias = event.codexAlias { FactRow(DashCopy.codexTask, alias) }
        if let reply = event.replyTarget { FactRow(DashCopy.repliesGoTo, reply) }
        if let type = event.messageType { FactRow(DashCopy.messageType, DashCopy.messageTypeName(type)) }
        if let route = event.route { FactRow(DashCopy.path, DashCopy.routeName(route)) }
        if let attempts = event.attempts {
            FactRow(DashCopy.attemptsLabel, DashCopy.attempts(attempts, of: event.maxAttempts))
        }
        if let detail = presentation.detail { FactRow(DashCopy.detail, detail) }
        if let length = event.contentLength { FactRow(DashCopy.messageLength, DashCopy.characters(length)) }
        if let expected = event.replyExpected { FactRow(DashCopy.replyExpected, expected ? DashCopy.yes : DashCopy.no) }
        FactRow(DashCopy.recordedBy, DashCopy.componentName(event.component))
        if let id = event.messageID {
            FactRow(DashCopy.columnMessageID, id)
        }
    }

    @ViewBuilder
    private var timeline: some View {
        if let id = event.messageID, let steps = history?.timeline(forMessage: id), !steps.isEmpty {
            ForEach(steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(DashboardFormat.time(step.date, now: now))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    StatusLabel(DashboardPresenter.presentation(step))
                        .fontWeight(step.id == event.id ? .semibold : .regular)
                }
                .accessibilityElement(children: .combine)
            }
            if steps.last?.kind.category == .outbound {
                Text(DashCopy.processingElsewhere)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(DashCopy.noMessageID)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Remote Commands

struct CommandsPage: View {
    @ObservedObject var store: DashboardStore
    @State private var problemsOnly = false
    @State private var selectedRecord: CommandRecord.ID?

    var body: some View {
        VStack(spacing: 0) {
            DashboardPageHeader(title: DashCopy.title(.commands), subtitle: store.historyFreshness, store: store)
            filterBar
            Divider()
            content
        }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            Picker(DashCopy.show, selection: $problemsOnly) {
                Text(DashCopy.scopeAllCommands).tag(false)
                Text(DashCopy.scopeProblems).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)
            .accessibilityLabel(DashCopy.show)
            if let device = store.deviceFilter {
                DeviceFilterToken(name: DeviceLabels.current.displayName(for: device)) { store.deviceFilter = nil }
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var records: [CommandRecord] {
        guard let history = store.history else { return [] }
        return DashboardPresenter.commands(history.commands, problemsOnly: problemsOnly, device: store.deviceFilter)
    }

    @ViewBuilder
    private var content: some View {
        let records = self.records
        if store.history == nil {
            EmptyStateView(symbol: "doc.text", title: store.historyFreshness)
        } else if store.history?.coverage.fileExists == false {
            EmptyStateView(symbol: "doc.text", title: DashCopy.noLogYet, detail: DashCopy.noLogYetDetail)
        } else if records.isEmpty {
            EmptyStateView(symbol: "terminal", title: DashCopy.noCommandsMatch,
                           detail: DashCopy.noCommandsMatchDetail)
        } else {
            VSplitView {
                table(records)
                    .frame(minHeight: 150, idealHeight: 300)
                inspector
                    .frame(minHeight: 160, idealHeight: 240)
            }
        }
    }

    private func table(_ records: [CommandRecord]) -> some View {
        Table(records, selection: $selectedRecord) {
            TableColumn(DashCopy.columnTime) { record in
                Text(DashboardFormat.time(record.sortDate, now: store.now))
                    .monospacedDigit()
            }
            .width(min: 80, ideal: 110)
            TableColumn(DashCopy.columnDevice) { record in
                Text(record.device.map(DeviceLabels.current.displayName) ?? DashCopy.notRecorded)
                    .foregroundStyle(record.device == nil ? .secondary : .primary)
            }
            .width(min: 90, ideal: 140)
            TableColumn(DashCopy.columnFrom) { record in
                Text(DashCopy.sourceName(record.source))
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 100)
            TableColumn(DashCopy.columnResult) { record in
                StatusLabel(DashboardPresenter.outcome(record))
            }
            .width(min: 150, ideal: 210)
            TableColumn(DashCopy.columnDuration) { record in
                Text(record.durationMs.map { DashboardFormat.duration(milliseconds: $0) } ?? "")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)
        }
        .accessibilityLabel(DashCopy.title(.commands))
    }

    @ViewBuilder
    private var inspector: some View {
        if let id = selectedRecord, let record = store.history?.commands.first(where: { $0.id == id }) {
            let outcome = DashboardPresenter.outcome(record)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        StatusLabel(outcome)
                            .font(.title3.weight(.semibold))
                        Spacer()
                        if let device = record.device {
                            Button(DashCopy.openDevice(DeviceLabels.current.displayName(for: device))) { store.showDevice(device) }
                        }
                    }
                    DashboardBox(title: DashCopy.commandDetails, source: .log) {
                        if let started = record.startedAt { FactRow(DashCopy.started, DashboardFormat.fullTime(started)) }
                        if let finished = record.finishedAt { FactRow(DashCopy.finished, DashboardFormat.fullTime(finished)) }
                        if let duration = record.durationMs {
                            FactRow(DashCopy.duration, DashboardFormat.duration(milliseconds: duration))
                        }
                        FactRow(DashCopy.columnDevice, record.device.map(DeviceLabels.current.displayName) ?? DashCopy.notRecorded,
                                muted: record.device == nil)
                        FactRow(DashCopy.columnFrom, DashCopy.sourceName(record.source))
                        if let route = record.route { FactRow(DashCopy.path, DashCopy.routeName(route)) }
                        if let length = record.commandLength { FactRow(DashCopy.commandLength, DashCopy.characters(length)) }
                        if let detail = outcome.detail { FactRow(DashCopy.detail, detail) }
                        FactRow(DashCopy.linkedBy, record.operationID == nil ? DashCopy.notLinked : DashCopy.linkedByOperation)
                    }
                    Text(DashCopy.commandTextNotShown)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
        } else {
            VStack(spacing: 0) {
                EmptyStateView(symbol: "sidebar.squares.right", title: DashCopy.selectCommand,
                               detail: DashCopy.commandsPageNote)
            }
        }
    }
}

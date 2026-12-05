//
//  MenuPresenter.swift
//  Agent Bridge menu-bar app
//
//  Pure mapping from store state to menu rows. No AppKit objects are created
//  here; StatusMenuController turns `StatusRow`s into NSMenuItems.
//
//  Layout of the menu (top to bottom):
//
//    Agent Bridge 0.1.0       ← name + bundle version; opens the dashboard
//    ─────
//    [Mac]  <bridge name for this Mac>
//           This Mac · Checked just now
//    ─────
//    Devices
//    [✓]    Mac-mini
//           Reachable · Local network · 24 ms
//    [✕]    Studio-PC
//           Not reachable · Internet
//    ─────
//    Codex Inbox
//    [tray] 3 waiting · 1 being delivered
//           2 Codex tasks connected
//    [!]    Delivery needs attention
//           1 couldn't be delivered · 1 task retrying
//    [✓]    Service running
//    ─────
//    Refresh  ⌘R / Show Logs in Finder / Open at Login
//    ─────
//    Quit Agent Bridge  ⌘Q
//
//  Accessibility rule: state is never carried by colour alone. Every row has
//  a distinct symbol *shape* (check, cross, triangle, question mark) and the
//  state in words, and the symbol has its own VoiceOver description.
//

import Foundation

/// One informational row: an SF Symbol, a title and an optional second line.
struct StatusRow: Equatable {
    /// Colour role for the symbol. Text always uses system label colours.
    enum Tone: Equatable {
        case good      // green
        case bad       // red
        case warning   // orange
        case neutral   // primary label colour
        case muted     // secondary label colour: unknown, empty, or not current
    }

    var symbol: String
    var tone: Tone
    /// VoiceOver description of the symbol itself, e.g. "Reachable".
    var symbolLabel: String
    var title: String
    var detail: String?
}

@MainActor
enum MenuPresenter {
    /// Shared formatter for "3 minutes ago" style text.
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .numeric
        return formatter
    }()

    /// "just now" for the first few seconds, then "45 seconds ago",
    /// "3 minutes ago", … Future dates (clock changes) are clamped to now.
    static func relative(_ date: Date, now: Date) -> String {
        let clamped = min(date, now)
        if now.timeIntervalSince(clamped) < 10 { return Copy.justNow }
        return relativeFormatter.localizedString(for: clamped, relativeTo: now)
    }

    // MARK: Header

    /// "This Mac" row: the bridge's name for this machine plus freshness.
    static func headerRow(store: StatusStore, now: Date) -> StatusRow {
        let freshness: String
        if store.isRefreshing {
            if let last = store.lastCycleFinishedAt {
                freshness = Copy.checkingSince(relative(last, now: now))
            } else {
                freshness = Copy.checking
            }
        } else if let last = store.lastCycleFinishedAt {
            freshness = Copy.checked(relative(last, now: now))
        } else {
            freshness = Copy.notCheckedYet
        }

        if let localName = store.devices.value?.localName {
            return StatusRow(
                symbol: "desktopcomputer", tone: .neutral, symbolLabel: Copy.thisMac,
                title: DeviceLabels.current.displayName(for: localName), detail: Copy.thisMacDetail(freshness)
            )
        }
        return StatusRow(
            symbol: "desktopcomputer", tone: .neutral, symbolLabel: Copy.thisMac,
            title: Copy.thisMac, detail: freshness
        )
    }

    // MARK: Devices

    static func deviceRows(_ probe: StatusStore.Probe<DeviceSnapshot>, now: Date) -> [StatusRow] {
        guard let snapshot = probe.value else {
            return [placeholderRow(
                probe: probe,
                checkingTitle: Copy.checkingDevices,
                unavailableTitle: Copy.devicesUnavailable
            )]
        }

        var rows: [StatusRow] = []
        let stale = isStale(probe, now: now)
        if let problem = refreshProblemRow(probe, now: now) {
            rows.append(problem)
        }

        if snapshot.devices.isEmpty {
            rows.append(StatusRow(
                symbol: "questionmark.circle", tone: .muted, symbolLabel: Copy.noDevices,
                title: Copy.noDevices, detail: Copy.noDevicesDetail
            ))
        } else {
            rows += snapshot.pairedDevices.compactMap { deviceRow($0, stale: stale) }
        }

        if snapshot.hiddenDeviceCount > 0 {
            rows.append(StatusRow(
                symbol: "ellipsis.circle", tone: .muted,
                symbolLabel: Copy.moreDevices(snapshot.hiddenDeviceCount),
                title: Copy.moreDevices(snapshot.hiddenDeviceCount), detail: nil
            ))
        }
        return rows
    }

    /// Name on the first line; state, connection path and latency on the
    /// second, e.g. "Reachable · Local network · 24 ms". When the data isn't
    /// current, the icon goes grey and the line reads "Last known: …" so old
    /// results are never mistaken for live ones.
    private static func deviceRow(_ group: PairedDevice, stale: Bool) -> StatusRow? {
        guard let device = group.preferredRoute else { return nil }
        let symbol: String
        let tone: StatusRow.Tone
        let state: String
        switch device.reachability {
        case .reachable:
            symbol = "checkmark.circle.fill"; tone = .good; state = Copy.reachable
        case .unreachable:
            symbol = "xmark.circle.fill"; tone = .bad; state = Copy.unreachable
        case .error:
            symbol = "exclamationmark.triangle.fill"; tone = .warning; state = Copy.probeError
        case .unknown:
            symbol = "questionmark.circle"; tone = .muted; state = Copy.unknownStatus
        }

        var parts = [state]
        switch device.transport {
        case .localNetwork?: parts.append(Copy.localNetwork)
        case .internet?: parts.append(Copy.internet)
        case nil: break
        }
        // Latency only means something for a peer that answered.
        if device.reachability == .reachable, let latency = device.latencyMs {
            parts.append(Copy.latency(latency))
        }
        let detail: String
        if group.routes.count > 1 {
            detail = group.routes.map { route in
                let network = route.transport == .localNetwork ? Copy.localNetwork : route.transport == .internet ? Copy.internet : route.name
                return "\(network): \(DashboardPresenter.reachability(route.reachability).step)"
            }.joined(separator: " · ")
        } else {
            detail = parts.joined(separator: " · ")
        }

        return StatusRow(
            symbol: symbol,
            tone: stale ? .muted : tone,
            symbolLabel: state,
            title: DeviceLabels.current.displayName(for: group.name),
            detail: stale ? Copy.lastKnown(detail) : detail
        )
    }

    // MARK: Codex inbox

    static func codexRows(_ probe: StatusStore.Probe<CodexSummary>, now: Date) -> [StatusRow] {
        guard let summary = probe.value else {
            return [placeholderRow(
                probe: probe,
                checkingTitle: Copy.checkingCodex,
                unavailableTitle: Copy.codexUnavailable
            )]
        }

        var rows: [StatusRow] = []
        let stale = isStale(probe, now: now)
        if let problem = refreshProblemRow(probe, now: now) {
            rows.append(problem)
        }

        // 1. Inbox counts.
        var counts: [String] = []
        if summary.totalWaiting > 0 { counts.append(Copy.waiting(summary.totalWaiting)) }
        if summary.staged > 0 { counts.append(Copy.beingDelivered(summary.staged)) }
        let inboxTitle = counts.isEmpty ? Copy.inboxEmpty : counts.joined(separator: " · ")

        var taskParts: [String] = []
        if summary.connectedTasks == 0 {
            taskParts.append(Copy.noTasksConnected)
        } else {
            taskParts.append(Copy.tasksConnected(summary.connectedTasks))
            if summary.pausedTasks > 0 { taskParts.append(Copy.tasksPaused(summary.pausedTasks)) }
        }
        rows.append(StatusRow(
            symbol: counts.isEmpty ? "tray" : "tray.full",
            tone: stale ? .muted : .neutral,
            symbolLabel: inboxTitle,
            title: inboxTitle,
            detail: taskParts.joined(separator: " · ")
        ))

        // 2. Delivery problems, broken down by kind.
        if summary.hasDeliveryProblems || summary.deadLetters > 0 {
            var problems: [String] = []
            if summary.waitingForUnconnectedTasks > 0 {
                problems.append(Copy.waitingForUnconnectedTask(summary.waitingForUnconnectedTasks))
            }
            if summary.tasksNotFound > 0 { problems.append(Copy.tasksNotFound(summary.tasksNotFound)) }
            if summary.tasksRetrying > 0 { problems.append(Copy.tasksRetrying(summary.tasksRetrying)) }
            if summary.deadLetters > 0 { problems.append(Copy.undeliverable(summary.deadLetters)) }
            let title = summary.hasDeliveryProblems ? Copy.deliveryNeedsAttention : Copy.previousDeliveryFailures
            rows.append(StatusRow(
                symbol: summary.hasDeliveryProblems ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath",
                tone: !stale && summary.hasDeliveryProblems ? .warning : .muted,
                symbolLabel: title,
                title: title,
                detail: problems.joined(separator: " · ")
            ))
        } else {
            rows.append(StatusRow(
                symbol: "checkmark.circle.fill",
                tone: stale ? .muted : .good,
                symbolLabel: Copy.noDeliveryProblems,
                title: Copy.noDeliveryProblems,
                detail: nil
            ))
        }

        // 3. Push service. "Not running" is only a problem when an enabled
        //    task is waiting on it (same rule as `codex doctor`).
        var serviceRow: StatusRow
        switch summary.service {
        case .running:
            serviceRow = StatusRow(
                symbol: "checkmark.circle.fill", tone: .good, symbolLabel: Copy.serviceRunning,
                title: Copy.serviceRunning, detail: nil
            )
        case .blocked:
            serviceRow = StatusRow(
                symbol: "exclamationmark.triangle.fill", tone: .warning,
                symbolLabel: Copy.serviceNeedsAttention,
                title: Copy.serviceNeedsAttention, detail: Copy.serviceDoctorHint
            )
        case .notRunning where summary.enabledTasks > 0:
            serviceRow = StatusRow(
                symbol: "xmark.circle.fill", tone: .bad, symbolLabel: Copy.serviceNotRunning,
                title: Copy.serviceNotRunning, detail: Copy.serviceMessagesWait
            )
        case .notRunning:
            serviceRow = StatusRow(
                symbol: "minus.circle", tone: .muted, symbolLabel: Copy.serviceNotRunning,
                title: Copy.serviceNotRunning, detail: Copy.serviceNotNeeded
            )
        }
        if stale { serviceRow.tone = .muted }
        rows.append(serviceRow)

        return rows
    }

    // MARK: Shared pieces

    /// Data is "not current" when the last refresh failed, or when it is old
    /// (typically: the menu was closed for a while and the new check hasn't
    /// come back yet).
    private static func isStale<Value>(_ probe: StatusStore.Probe<Value>, now: Date) -> Bool {
        if probe.failure != nil { return true }
        guard let capturedAt = probe.valueAt else { return true }
        return now.timeIntervalSince(capturedAt) > StatusStore.staleAfter
    }

    /// Shown above kept data when the latest refresh failed, e.g.
    /// "Couldn't refresh — Showing results from 3 minutes ago. The check took too long."
    /// This is what keeps "the check failed" visibly different from
    /// "the device is offline".
    private static func refreshProblemRow<Value>(_ probe: StatusStore.Probe<Value>, now: Date) -> StatusRow? {
        guard let failure = probe.failure, let capturedAt = probe.valueAt else { return nil }
        return StatusRow(
            symbol: "exclamationmark.triangle.fill", tone: .warning, symbolLabel: Copy.couldNotRefresh,
            title: Copy.couldNotRefresh,
            detail: Copy.showingResultsFrom(relative(capturedAt, now: now), reason: Copy.failureReason(failure))
        )
    }

    /// Single row for a section that has never had good data: checking,
    /// unavailable (with the reason), or not checked yet.
    private static func placeholderRow<Value>(
        probe: StatusStore.Probe<Value>,
        checkingTitle: String,
        unavailableTitle: String
    ) -> StatusRow {
        if probe.inFlight {
            return StatusRow(
                symbol: "ellipsis.circle", tone: .muted, symbolLabel: checkingTitle,
                title: checkingTitle, detail: nil
            )
        }
        if let failure = probe.failure {
            return StatusRow(
                symbol: "exclamationmark.triangle.fill", tone: .warning, symbolLabel: unavailableTitle,
                title: unavailableTitle, detail: Copy.failureReason(failure)
            )
        }
        return StatusRow(
            symbol: "questionmark.circle", tone: .muted, symbolLabel: Copy.notCheckedYet,
            title: Copy.notCheckedYet, detail: nil
        )
    }
}

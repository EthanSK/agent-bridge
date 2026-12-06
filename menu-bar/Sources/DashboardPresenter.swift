//
//  DashboardPresenter.swift
//  Agent Bridge menu-bar app
//
//  Pure mapping from data (probe snapshots + log history) to what the
//  dashboard shows: event step names, symbols and tones, the "Needs
//  attention" list, and number/time formatting. No SwiftUI here, so the
//  rules can be tested with synthetic values.
//
//  Honesty rules shared by every page:
//    * Live (probe) results and history (log) are labelled differently and
//      never merged: "reachable now" only ever comes from the live check.
//    * "Written to its inbox" is not "processed": processing happens on the
//      other Mac and is recorded in ITS log, which this app doesn't read.
//    * Missing data reads "Not recorded" / "Not available", never 0.
//

import Foundation

// MARK: - Event presentation

struct EventPresentation: Equatable {
    var step: String
    var symbol: String
    var tone: StatusRow.Tone
    /// Extra fact for this step (e.g. the Codex delivery path), if any.
    var detail: String?
}

enum DashboardPresenter {
    typealias D = Copy.Dashboard

    static func presentation(_ event: ActivityEvent) -> EventPresentation {
        switch event.kind {
        // Sent
        case .sendStarted:
            return .init(step: D.stepSending, symbol: "arrow.up.circle", tone: .neutral)
        case .sendRetried:
            return .init(step: D.stepRetrying, symbol: "arrow.clockwise.circle", tone: .warning)
        case .sendFailed:
            return .init(step: D.stepSendFailed, symbol: "xmark.octagon.fill", tone: .bad)
        case .writtenToInbox:
            return event.route == .sameMac
                ? .init(step: D.stepWrittenHere, symbol: "tray.and.arrow.down.fill", tone: .good)
                : .init(step: D.stepWrittenThere, symbol: "tray.and.arrow.down.fill", tone: .good)
        case .localSendStarted:
            return .init(step: D.stepSendingHere, symbol: "arrow.up.circle", tone: .neutral)
        case .localSendFailed:
            return .init(step: D.stepWriteHereFailed, symbol: "xmark.octagon.fill", tone: .bad)
        case .codexSendStarted:
            return .init(step: D.stepCodexSending, symbol: "arrow.up.circle", tone: .neutral)
        case .codexSendWritten:
            return .init(step: D.stepCodexWritten, symbol: "tray.and.arrow.down.fill", tone: .good)
        case .codexSendFailed:
            return .init(step: D.stepCodexSendFailed, symbol: "xmark.octagon.fill", tone: .bad)

        // Received
        case .received:
            return .init(step: D.stepArrivedClaude, symbol: "tray.and.arrow.down", tone: .neutral)
        case .handedToSession:
            return .init(step: D.stepHandedToSession, symbol: "checkmark.circle.fill", tone: .good)
        case .handOffFailed:
            return .init(step: D.stepHandOffFailed, symbol: "exclamationmark.triangle.fill", tone: .bad)
        case .codexClaimed:
            return .init(step: D.stepCodexClaimed, symbol: "tray.and.arrow.down", tone: .neutral)
        case .codexQueuedBehindTurn:
            return .init(step: D.stepCodexQueued, symbol: "hourglass", tone: .muted)
        case .codexTurnStarted:
            return .init(step: D.stepCodexTurnStarted, symbol: "play.circle", tone: .neutral)
        case .codexDelivered:
            return .init(step: D.stepCodexDelivered, symbol: "checkmark.circle.fill", tone: .good,
                         detail: event.reason.flatMap(D.deliveredReason))
        case .codexRetrying:
            return .init(step: D.stepCodexRetrying, symbol: "arrow.clockwise.circle", tone: .warning,
                         detail: attemptsText(event))
        case .codexOutcomeUnknown:
            return .init(step: D.stepCodexUnclear, symbol: "questionmark.circle", tone: .warning)
        case .codexExpired:
            return .init(step: D.stepCodexExpired, symbol: "clock", tone: .bad)
        case .codexDeadLettered:
            return .init(step: D.stepCodexDeadLettered, symbol: "xmark.octagon.fill", tone: .bad,
                         detail: event.reason.flatMap(D.deadLetterReason))
        case .codexDuplicateSkipped:
            return .init(step: D.stepCodexDuplicate, symbol: "doc.on.doc", tone: .muted)
        case .codexQuarantined:
            return .init(step: D.stepCodexQuarantined, symbol: "exclamationmark.triangle.fill", tone: .warning)

        // Commands
        case .cliRunStarted, .toolRunStarted:
            return .init(step: D.stepCommandStarted, symbol: "terminal", tone: .neutral)
        case .cliRunSucceeded, .cliRunFailed, .toolRunCompleted:
            if let code = event.exitCode ?? (event.kind == .cliRunSucceeded ? 0 : nil) {
                return code == 0
                    ? .init(step: D.stepCommandSucceeded, symbol: "checkmark.circle.fill", tone: .good)
                    : .init(step: D.exitCode(code), symbol: "exclamationmark.circle.fill", tone: .warning)
            }
            return .init(step: D.stepCommandFinished, symbol: "terminal", tone: .neutral)
        case .toolRunFailed:
            return .init(step: D.stepCommandCouldNotRun, symbol: "xmark.octagon.fill", tone: .bad)

        // Reachability checks someone ran (history)
        case .statusOnline:
            return .init(step: D.stepCheckReachable, symbol: "checkmark.circle", tone: .good,
                         detail: event.latencyMs.map(Copy.latency))
        case .statusOffline:
            return .init(step: D.stepCheckUnreachable, symbol: "xmark.circle", tone: .bad)
        case .statusProbeError:
            return .init(step: D.stepCheckFailed, symbol: "exclamationmark.triangle", tone: .warning)
        case .toolStatus:
            switch event.reachable {
            case true?: return .init(step: D.stepCheckReachable, symbol: "checkmark.circle", tone: .good)
            case false?: return .init(step: D.stepCheckUnreachable, symbol: "xmark.circle", tone: .bad)
            case nil: return .init(step: D.stepCheckRan, symbol: "questionmark.circle", tone: .muted)
            }

        // Notifications
        case .notifyStarted, .toolNotify:
            return .init(step: D.stepNotificationRequested, symbol: "bell", tone: .neutral)
        case .notifyDone:
            return .init(step: D.stepNotificationShown, symbol: "bell.fill", tone: .good)
        case .notifyFailed, .toolNotifyFailed:
            return .init(step: D.stepNotificationFailed, symbol: "bell.slash", tone: .warning)

        // Learnings
        case .learningAdded, .toolLearningAdded:
            return .init(step: D.stepLearningRecorded, symbol: "lightbulb", tone: .neutral)
        case .learningsSynced:
            return .init(step: D.stepLearningsSynced, symbol: "arrow.triangle.2.circlepath", tone: .neutral,
                         detail: D.learningsSyncCounts(pulled: event.learningsPulled, pushed: event.learningsPushed))
        case .learningPushFailed, .toolLearningPushIncomplete:
            return .init(step: D.stepLearningNotShared, symbol: "exclamationmark.triangle", tone: .warning)

        // Pairing
        case .paired:
            return .init(step: D.stepPaired, symbol: "link", tone: .good)
        case .unpaired:
            return .init(step: D.stepUnpaired, symbol: "link.badge.plus", tone: .muted)

        // Codex setup / service
        case .codexBound:
            return .init(step: D.stepTaskConnected, symbol: "link", tone: .good)
        case .codexUnbound:
            return .init(step: D.stepTaskDisconnected, symbol: "minus.circle", tone: .muted)
        case .codexEnabled:
            return .init(step: D.stepTaskResumed, symbol: "play.circle", tone: .neutral)
        case .codexDisabled:
            return .init(step: D.stepTaskPaused, symbol: "pause.circle", tone: .muted)
        case .codexServiceStarted:
            return .init(step: D.stepCodexServiceStarted, symbol: "play.circle.fill", tone: .good,
                         detail: event.version.map(D.version))
        case .codexServiceStopped:
            return .init(step: D.stepCodexServiceStopped, symbol: "stop.circle", tone: .muted)
        case .codexServiceBlockedTeardown, .codexServiceBlockedLease:
            return .init(step: D.stepCodexServiceBlocked, symbol: "exclamationmark.triangle.fill", tone: .warning)

        // Claude Code receiver
        case .receiverLeaseAcquired:
            return .init(step: D.stepWatcherStarted, symbol: "eye", tone: .good)
        case .receiverLeaseLost:
            return .init(step: D.stepWatcherLost, symbol: "eye.slash", tone: .warning)
        case .receiverStopped:
            return .init(step: D.stepWatcherStopped, symbol: "eye.slash", tone: .muted)
        case .mcpServerReady:
            return .init(step: D.stepMCPReady, symbol: "puzzlepiece.extension", tone: .neutral)

        // Chime
        case .chimeStarted:
            return .init(step: D.stepChimeStarted, symbol: "bell.and.waves.left.and.right", tone: .neutral)
        case .chimeStopped:
            return .init(step: D.stepChimeStopped, symbol: "bell.slash", tone: .muted)
        }
    }

    /// Live reachability words + symbol (same shapes as the menu's rows).
    static func reachability(_ state: DeviceSnapshot.Device.Reachability) -> EventPresentation {
        switch state {
        case .reachable: return .init(step: Copy.reachable, symbol: "checkmark.circle.fill", tone: .good)
        case .unreachable: return .init(step: Copy.unreachable, symbol: "xmark.circle.fill", tone: .bad)
        case .error: return .init(step: Copy.probeError, symbol: "exclamationmark.triangle.fill", tone: .warning)
        case .unknown: return .init(step: Copy.unknownStatus, symbol: "questionmark.circle", tone: .muted)
        }
    }

    /// One Codex task's live state, most important first: thread missing,
    /// retrying, paused, or ready.
    static func taskState(_ binding: CodexDetails.Binding) -> EventPresentation {
        if binding.threadFound == false {
            return .init(step: D.taskThreadMissing, symbol: "exclamationmark.triangle.fill", tone: .warning)
        }
        if binding.retry != nil {
            return .init(step: D.taskRetrying, symbol: "arrow.clockwise.circle", tone: .warning)
        }
        if !binding.enabled {
            return .init(step: D.paused, symbol: "pause.circle", tone: .muted)
        }
        return .init(step: D.taskReady, symbol: "checkmark.circle.fill", tone: .good)
    }

    // MARK: Message filtering (Messages page)

    enum MessageScope: String, CaseIterable, Identifiable {
        case all, sent, received, problems
        var id: String { rawValue }
    }

    /// Message steps for the Messages page, newest first. `device` matches
    /// the recorded peer case-insensitively; `search` matches device,
    /// targets, message id, Codex task and the step's wording.
    static func messageEvents(
        _ events: [ActivityEvent], scope: MessageScope, device: String?, search: String, labels: DeviceLabels = .current
    ) -> [ActivityEvent] {
        let deviceKey = device?.lowercased()
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return events.filter { event in
            guard event.kind.isMessage else { return false }
            switch scope {
            case .all: break
            case .sent: guard event.kind.category == .outbound else { return false }
            case .received: guard event.kind.category == .inbound else { return false }
            case .problems: guard isProblem(event) else { return false }
            }
            if let deviceKey, event.peer?.lowercased() != deviceKey { return false }
            if query.isEmpty { return true }
            let haystack = [event.peer, event.peer.map(labels.displayName), event.target, event.replyTarget,
                            event.messageID, event.codexAlias, presentation(event).step]
            return haystack.contains { $0?.lowercased().contains(query) == true }
        }
    }

    /// Commands for the Remote Commands page, newest first.
    static func commands(_ records: [CommandRecord], problemsOnly: Bool, device: String?) -> [CommandRecord] {
        let deviceKey = device?.lowercased()
        return records.filter { record in
            if problemsOnly && !isProblem(record) { return false }
            if let deviceKey, record.device?.lowercased() != deviceKey { return false }
            return true
        }
    }

    private static func attemptsText(_ event: ActivityEvent) -> String? {
        guard let attempts = event.attempts else { return nil }
        return D.attempts(attempts, of: event.maxAttempts)
    }

    /// "Sent" / "Received" / nil for non-message events.
    static func direction(_ event: ActivityEvent) -> String? {
        switch event.kind.category {
        case .outbound: return D.directionSent
        case .inbound: return D.directionReceived
        default: return nil
        }
    }

    /// Problems filter on the Messages page: anything that failed, retried
    /// or ended unclear, plus warnings/errors the producer flagged.
    static func isProblem(_ event: ActivityEvent) -> Bool {
        switch presentation(event).tone {
        case .bad, .warning: return true
        default: return event.level != .info
        }
    }

    // MARK: Command presentation

    static func outcome(_ record: CommandRecord) -> EventPresentation {
        switch record.outcome {
        case .exited(0):
            return .init(step: D.exitZero, symbol: "checkmark.circle.fill", tone: .good)
        case .exited(255):
            // ssh returns 255 for its own errors, but a remote command can
            // also exit 255, so this is phrased as a likely cause only.
            return .init(step: D.exitCode(255), symbol: "exclamationmark.circle.fill", tone: .warning,
                         detail: D.exit255Hint)
        case .exited(let code):
            return .init(step: D.exitCode(code), symbol: "exclamationmark.circle.fill", tone: .warning)
        case .couldNotRun:
            return .init(step: D.commandRequestFailed, symbol: "xmark.octagon.fill", tone: .bad,
                         detail: D.commandRequestFailedHint)
        case .resultInSeparateEntry:
            return .init(step: D.commandResultSeparate, symbol: "arrow.right.circle", tone: .muted,
                         detail: D.commandResultSeparateHint)
        case .noResultRecorded:
            return .init(step: D.commandNoResult, symbol: "questionmark.circle", tone: .muted,
                         detail: record.operationID == nil ? D.commandNoResultOlderHint : D.commandNoResultHint)
        }
    }

    static func isProblem(_ record: CommandRecord) -> Bool {
        switch record.outcome {
        case .couldNotRun: return true
        case .exited(let code): return code != 0
        default: return false
        }
    }

    // MARK: Needs attention

    struct AttentionItem: Identifiable, Equatable {
        enum Severity: Int, Equatable { case problem = 0, warning = 1, info = 2 }
        let id: String
        let severity: Severity
        let title: String
        let detail: String?
        let destination: DashboardSection
        /// Set when the item is about one device (opens it on the Devices page).
        var device: String?
    }

    /// Everything worth a look, most serious first. Live problems come from
    /// the probes; recent failures from the last 24 hours of this Mac's log.
    static func attention(
        devices: StatusStore.Probe<DeviceSnapshot>,
        codex: StatusStore.Probe<CodexSummary>,
        details: CodexDetails?,
        history: ActivityHistory?,
        now: Date
    ) -> [AttentionItem] {
        var items: [AttentionItem] = []

        // The CLI itself.
        if devices.failure == .notFound && codex.failure == .notFound {
            items.append(.init(id: "cli-missing", severity: .problem, title: D.attentionCLIMissing,
                               detail: D.attentionCLIMissingDetail, destination: .diagnostics))
        } else {
            if devices.value == nil, let failure = devices.failure {
                items.append(.init(id: "devices-unavailable", severity: .warning, title: Copy.devicesUnavailable,
                                   detail: Copy.failureReason(failure), destination: .diagnostics))
            }
            if codex.value == nil, let failure = codex.failure {
                items.append(.init(id: "codex-unavailable", severity: .warning, title: Copy.codexUnavailable,
                                   detail: Copy.failureReason(failure), destination: .diagnostics))
            }
        }

        // Live device state (the latest check; "last known" if it failed since).
        if let snapshot = devices.value {
            let lastKnown = devices.failure != nil || devices.valueAt.map { now.timeIntervalSince($0) > StatusStore.staleAfter } == true
            for device in snapshot.pairedDevices {
                let displayName = DeviceLabels.current.displayName(for: device.name)
                let routeName = device.preferredRoute?.name ?? device.name
                switch device.reachability {
                case .unreachable:
                    items.append(.init(id: "device-\(device.name)", severity: .problem,
                                       title: D.attentionUnreachable(displayName),
                                       detail: lastKnown ? D.attentionLastKnown : D.attentionLiveCheck,
                                       destination: .devices, device: routeName))
                case .error:
                    items.append(.init(id: "device-\(device.name)", severity: .warning,
                                       title: D.attentionCouldNotCheck(displayName),
                                       detail: lastKnown ? D.attentionLastKnown : D.attentionCouldNotCheckDetail,
                                       destination: .devices, device: routeName))
                case .reachable, .unknown:
                    break
                }
            }
        }

        // Live Codex inbox.
        if let summary = codex.value {
            switch summary.service {
            case .blocked:
                items.append(.init(id: "codex-blocked", severity: .problem, title: Copy.serviceNeedsAttention,
                                   detail: Copy.serviceDoctorHint, destination: .codex))
            case .notRunning where summary.enabledTasks > 0:
                items.append(.init(id: "codex-stopped", severity: .problem, title: D.attentionCodexStopped,
                                   detail: Copy.serviceMessagesWait, destination: .codex))
            default:
                break
            }
            if summary.tasksNotFound > 0 {
                items.append(.init(id: "codex-not-found", severity: .warning,
                                   title: D.attentionTasksNotFound(summary.tasksNotFound),
                                   detail: D.attentionTasksNotFoundDetail, destination: .codex))
            }
            if summary.tasksRetrying > 0 {
                items.append(.init(id: "codex-retrying", severity: .warning,
                                   title: D.attentionTasksRetrying(summary.tasksRetrying),
                                   detail: nil, destination: .codex))
            }
            if summary.waitingForUnconnectedTasks > 0 {
                items.append(.init(id: "codex-unbound", severity: .warning,
                                   title: Copy.waitingForUnconnectedTask(summary.waitingForUnconnectedTasks),
                                   detail: D.attentionUnboundDetail, destination: .codex))
            }
        }
        if let details, details.serviceVersionDiffers,
           let running = details.serviceVersion, let installed = details.receiverVersion {
            items.append(.init(id: "codex-version", severity: .info,
                               title: D.attentionCodexVersion(running: running, installed: installed),
                               detail: D.attentionCodexVersionDetail, destination: .codex))
        }

        // Recent failures from the log (last 24 hours only).
        if let history, history.coverage.fileExists {
            let recent = history.totalsLast24Hours
            if recent.sendFailures > 0 {
                items.append(.init(id: "log-send-failures", severity: .warning,
                                   title: D.attentionSendFailures(recent.sendFailures),
                                   detail: D.last24HoursFromLog, destination: .messages))
            }
            if recent.handOffFailures > 0 {
                items.append(.init(id: "log-handoff-failures", severity: .warning,
                                   title: D.attentionHandOffFailures(recent.handOffFailures),
                                   detail: D.last24HoursFromLog, destination: .messages))
            }
            if recent.codexDeadLettered > 0 {
                items.append(.init(id: "log-codex-dead", severity: .warning,
                                   title: D.attentionCodexDeadLettered(recent.codexDeadLettered),
                                   detail: D.last24HoursFromLog, destination: .messages))
            }
            if recent.commandsCouldNotRun > 0 {
                items.append(.init(id: "log-commands", severity: .info,
                                   title: D.attentionCommandsCouldNotRun(recent.commandsCouldNotRun),
                                   detail: D.last24HoursFromLog, destination: .commands))
            }
        } else if let history, !history.coverage.fileExists {
            items.append(.init(id: "log-missing", severity: .info, title: D.attentionNoLog,
                               detail: D.attentionNoLogDetail, destination: .diagnostics))
        }

        return items.enumerated()
            .sorted { ($0.element.severity.rawValue, $0.offset) < ($1.element.severity.rawValue, $1.offset) }
            .map(\.element)
    }
}

// MARK: - Formatting

enum DashboardFormat {
    /// "14:32:05" today, "3 Dec, 14:32" this year, otherwise with the year.
    static func time(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour().minute().second())
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute())
    }

    /// Full date and time for detail panes.
    static func fullTime(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute().second())
    }

    /// "850 ms", "4.2 s", "3 min 4 s", "2 h 5 min".
    static func duration(milliseconds: Int) -> String {
        if milliseconds < 1_000 { return "\(milliseconds) ms" }
        let seconds = Double(milliseconds) / 1_000
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        let total = Int(seconds.rounded())
        if total < 3_600 { return "\(total / 60) min \(total % 60) s" }
        return "\(total / 3_600) h \((total % 3_600) / 60) min"
    }

    static func bytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }

    /// Replaces the home folder with "~" so full user paths aren't shown.
    /// Short message id for tables ("msg-1a2b3c4d…" → first 14 characters).
    static func shortID(_ id: String) -> String {
        id.count <= 16 ? id : String(id.prefix(15)) + "…"
    }
}

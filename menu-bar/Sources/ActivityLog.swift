//
//  ActivityLog.swift
//  Agent Bridge menu-bar app
//
//  Bounded, privacy-first reader for this Mac's unified Agent Bridge event log
//  (`~/.agent-bridge/logs/agent-bridge.log`, NDJSON, one event per line).
//
//  Who writes that file (the producers this reader understands):
//    * the bash CLI `agent-bridge`         — `cli.run.*`, `cli.status.*`,
//      `cli.notify.*`, `cli.learnings.*`, `cli.pair.done`, `cli.unpair.done`
//    * the MCP server (Claude Code plugin) — `message.send_*`,
//      `message.delivered`, `message.received`, `message.pushed_to_channel`,
//      `tool.bridge_run_command*`, `tool.bridge_status`, `tool.bridge_notify*`,
//      `watcher.lease_*`, `server.ready`
//    * the Codex channel                   — `codex.send_*`,
//      `codex.message_received`, `codex.turn_started`, `codex.delivery_*`,
//      `codex.binding_*`, `codex.service_*`
//    * the chime service                   — `chime.started` / `chime.stopped`
//  OpenClaw's channel plugin logs to its own gateway log, so OpenClaw receipts
//  are NOT in this file, and other Macs keep their own copies of this log.
//  The dashboard says so instead of implying fleet-wide coverage.
//
//  Privacy rules this file enforces (the dashboard depends on them):
//    1. ALLOWLIST ONLY. A line becomes an event only when its `event` name is
//       one of `ActivityEvent.Kind`. Everything else is counted, never kept.
//    2. Only the context fields declared in `ContextWire` are decoded. Free
//       text is never declared, so it never becomes a Swift value: no `msg`,
//       no shell `command`, no `stderr`/`error`, no message bodies, no hosts,
//       ports or users, no `cwd`/workspace paths, no thread ids, no learning
//       titles/tags/queries.
//    3. Shallow typed validation. Every kept string is checked against a
//       narrow shape (identifier, bridge target, machine name, version) and a
//       length cap; numbers are range-checked. A field that fails is dropped,
//       not "repaired". Reason strings are mapped to a fixed enum because some
//       producers append error text after a reason code.
//    4. Bounded work. Only the newest `byteBudget` bytes are read, oversized
//       lines are skipped, at most `maxEvents` events are kept, and nothing is
//       ever written, exported or logged by this reader.
//
//  The reader is synchronous and pure (file in, value out). `DashboardStore`
//  runs it on a background queue and only when the file's size/date changed.
//

import Foundation

// MARK: - One decoded event

/// A single allowlisted event, with only validated, display-safe fields.
struct ActivityEvent: Identifiable, Equatable, Sendable {
    /// Every event name we understand. Raw values are the producers' names.
    enum Kind: String, CaseIterable, Sendable {
        // Messages this Mac sent (MCP server / Codex CLI fallback).
        case sendStarted = "message.send_start"
        case sendRetried = "message.send_retry"
        case sendFailed = "message.send_failed"
        /// Remote: the JSON file landed in the peer's inbox over SSH. Local:
        /// written to this Mac's own inbox. Neither means "processed".
        case writtenToInbox = "message.delivered"
        case localSendStarted = "message.local_send_start"
        case localSendFailed = "message.local_send_failed"
        case codexSendStarted = "codex.send_start"
        case codexSendWritten = "codex.send_delivered"
        case codexSendFailed = "codex.send_failed"

        // Messages this Mac received.
        /// Claude Code persona watcher saw a new inbox file.
        case received = "message.received"
        /// The MCP server pushed it into the running Claude Code session.
        case handedToSession = "message.pushed_to_channel"
        case handOffFailed = "message.push_failed"
        /// The Codex service claimed a file for a bound task.
        case codexClaimed = "codex.message_received"
        case codexQueuedBehindTurn = "codex.queue_deferred_active_turn"
        case codexTurnStarted = "codex.turn_started"
        /// Recorded as durably inside the Codex thread.
        case codexDelivered = "codex.delivery_finalized"
        case codexRetrying = "codex.delivery_retry"
        case codexOutcomeUnknown = "codex.delivery_indeterminate"
        case codexExpired = "codex.delivery_expired_before_send"
        case codexDeadLettered = "codex.delivery_exhausted"
        case codexDuplicateSkipped = "codex.duplicate_skipped"
        case codexQuarantined = "codex.quarantined"

        // Remote shell commands (`agent-bridge run`, `bridge_run_command`).
        case cliRunStarted = "cli.run.start"
        case cliRunSucceeded = "cli.run.done"
        case cliRunFailed = "cli.run.failed"
        case toolRunStarted = "tool.bridge_run_command"
        /// Optional newer completion record (operation_id, exit_code, duration_ms).
        case toolRunCompleted = "tool.bridge_run_command.completed"
        case toolRunFailed = "tool.bridge_run_command.failed"

        // Reachability checks someone ran by hand (history, not live).
        case statusOnline = "cli.status.online"
        case statusOffline = "cli.status.offline"
        case statusProbeError = "cli.status.probe_error"
        case toolStatus = "tool.bridge_status"

        // Notifications.
        case notifyStarted = "cli.notify.start"
        case notifyDone = "cli.notify.done"
        case notifyFailed = "cli.notify.failed"
        case toolNotify = "tool.bridge_notify"
        case toolNotifyFailed = "tool.bridge_notify.failed"

        // Shared learnings.
        case learningAdded = "cli.learnings.add"
        case learningsSynced = "cli.learnings.sync"
        case learningPushFailed = "cli.learnings.push_failed"
        case toolLearningAdded = "tool.bridge_learnings_add"
        case toolLearningPushIncomplete = "tool.bridge_learnings_add.push_incomplete"

        // Pairing.
        case paired = "cli.pair.done"
        case unpaired = "cli.unpair.done"

        // Codex task setup and its delivery service.
        case codexBound = "codex.binding_created"
        case codexUnbound = "codex.binding_removed"
        case codexEnabled = "codex.binding_enabled"
        case codexDisabled = "codex.binding_disabled"
        case codexServiceStarted = "codex.service_started"
        case codexServiceStopped = "codex.service_stopped"
        case codexServiceBlockedTeardown = "codex.service_start_blocked_teardown_poison"
        case codexServiceBlockedLease = "codex.service_start_blocked_unreadable_lease"

        // Claude Code receiver (MCP server inbox watcher).
        case receiverLeaseAcquired = "watcher.lease_acquired"
        case receiverLeaseLost = "watcher.lease_lost"
        case receiverStopped = "watcher.stopped"
        case mcpServerReady = "server.ready"

        // Chime service.
        case chimeStarted = "chime.started"
        case chimeStopped = "chime.stopped"

        enum Category: Sendable, Equatable {
            case outbound, inbound, command, check, notification, learnings, pairing, codexSetup, receiver, chime
        }

        var category: Category {
            switch self {
            case .sendStarted, .sendRetried, .sendFailed, .writtenToInbox, .localSendStarted,
                 .localSendFailed, .codexSendStarted, .codexSendWritten, .codexSendFailed:
                return .outbound
            case .received, .handedToSession, .handOffFailed, .codexClaimed, .codexQueuedBehindTurn,
                 .codexTurnStarted, .codexDelivered, .codexRetrying, .codexOutcomeUnknown, .codexExpired,
                 .codexDeadLettered, .codexDuplicateSkipped, .codexQuarantined:
                return .inbound
            case .cliRunStarted, .cliRunSucceeded, .cliRunFailed, .toolRunStarted, .toolRunCompleted, .toolRunFailed:
                return .command
            case .statusOnline, .statusOffline, .statusProbeError, .toolStatus:
                return .check
            case .notifyStarted, .notifyDone, .notifyFailed, .toolNotify, .toolNotifyFailed:
                return .notification
            case .learningAdded, .learningsSynced, .learningPushFailed, .toolLearningAdded, .toolLearningPushIncomplete:
                return .learnings
            case .paired, .unpaired:
                return .pairing
            case .codexBound, .codexUnbound, .codexEnabled, .codexDisabled, .codexServiceStarted,
                 .codexServiceStopped, .codexServiceBlockedTeardown, .codexServiceBlockedLease:
                return .codexSetup
            case .receiverLeaseAcquired, .receiverLeaseLost, .receiverStopped, .mcpServerReady:
                return .receiver
            case .chimeStarted, .chimeStopped:
                return .chime
            }
        }

        /// Message events: both directions of the message timeline.
        var isMessage: Bool { category == .outbound || category == .inbound }

        /// Lookup used by the fast pre-filter and the decoder.
        static let byName: [String: Kind] = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0) })
    }

    enum Component: String, CaseIterable, Sendable {
        case cli
        case mcpServer = "mcp-server"
        case codexChannel = "codex-channel"
        case chime
        case other
    }

    enum Level: Sendable, Equatable { case info, warning, error }

    /// How the producer says it reached the other side.
    enum Route: Sendable, Equatable { case localNetwork, internet, sameMac, ssh }

    /// `BridgeMessage.type` (mcp-server/src/inbox.ts).
    enum MessageType: Sendable, Equatable { case message, reply, command, response }

    /// Fixed reason codes. Producers sometimes append error text after the
    /// code (e.g. `attempts_exhausted: <error>`), so we keep only the code.
    enum Reason: Sendable, Equatable {
        // codex.delivery_finalized
        case startedNewTurn          // turn_started
        case steeredIntoActiveTurn   // steered
        case alreadyInThread         // probe_found_in_thread
        // codex.delivery_exhausted
        case expiredBeforeSend       // ttl_expired_before_send
        case attemptsExhausted       // attempts_exhausted[: …]
        case unclearSendNotFound     // indeterminate_ambiguous_send_absent_no_resend
        case unclearProbeUnavailable // indeterminate_delivery_probe_unavailable
        case finishingEarlierFailure // dead_letter_retry
        case other

        static func parse(_ raw: String?) -> Reason? {
            guard let raw else { return nil }
            // Only the leading code before any ":" or space is ever looked at.
            let code = raw.prefix { $0 != ":" && $0 != " " }
            switch code {
            case "turn_started": return .startedNewTurn
            case "steered": return .steeredIntoActiveTurn
            case "probe_found_in_thread": return .alreadyInThread
            case "ttl_expired_before_send": return .expiredBeforeSend
            case "attempts_exhausted": return .attemptsExhausted
            case "indeterminate_ambiguous_send_absent_no_resend": return .unclearSendNotFound
            case "indeterminate_delivery_probe_unavailable": return .unclearProbeUnavailable
            case "dead_letter_retry": return .finishingEarlierFailure
            default: return .other
            }
        }
    }

    /// Byte offset of the line in the log file. Stable across re-reads of the
    /// same file, so table selection survives a refresh.
    let id: Int
    let date: Date
    let kind: Kind
    let component: Component
    let level: Level

    /// The other machine: `to` for sends, `from` for receipts, `machine` for
    /// commands, checks, notifications, syncs and pairing.
    var peer: String?
    var target: String?
    /// `from_target`: where a reply is expected to go.
    var replyTarget: String?
    var messageID: String?
    var messageType: MessageType?
    var route: Route?
    var exitCode: Int?
    var durationMs: Int?
    var latencyMs: Int?
    var operationID: String?
    var commandLength: Int?
    var contentLength: Int?
    var attempts: Int?
    var maxAttempts: Int?
    var codexAlias: String?
    var reason: Reason?
    var reachable: Bool?
    var replyExpected: Bool?
    var learningsPulled: Int?
    var learningsPushed: Int?
    var version: String?
}

// MARK: - Remote command history

/// One remote shell command as far as this Mac's log records it.
///
/// Records are merged ONLY by a recorded `operation_id` (newer producers).
/// Older records have no shared id, so a start and its result stay separate
/// rows: guessing a match by time could pair two different runs.
struct CommandRecord: Identifiable, Equatable, Sendable {
    enum Source: Sendable, Equatable {
        /// `agent-bridge run` in a terminal.
        case terminal
        /// The `bridge_run_command` MCP tool, called by an agent.
        case agentTool
    }

    enum Outcome: Sendable, Equatable {
        /// A recorded exit code (0 = success).
        case exited(Int)
        /// The tool reported that it couldn't run the command (no exit code recorded).
        case couldNotRun
        /// Older terminal start record: its result is a separate entry.
        case resultInSeparateEntry
        /// A start with no recorded result (older agent-tool records never
        /// logged one; newer ones may still be running or were interrupted).
        case noResultRecorded
    }

    let id: String
    let source: Source
    var device: String?
    var startedAt: Date?
    var finishedAt: Date?
    var outcome: Outcome
    var durationMs: Int?
    var commandLength: Int?
    var operationID: String?
    var route: ActivityEvent.Route?

    /// Newest time we know about, for ordering.
    var sortDate: Date { finishedAt ?? startedAt ?? .distantPast }

    var succeeded: Bool { outcome == .exited(0) }
    var exitedNonZero: Bool {
        if case .exited(let code) = outcome { return code != 0 }
        return false
    }
}

// MARK: - Aggregates

/// What this Mac's log says about one paired device. All of it is history;
/// live reachability comes from the device probe, never from here.
struct DeviceHistory: Equatable, Sendable {
    struct RecordedCheck: Equatable, Sendable {
        enum Result: Equatable, Sendable { case reachable(latencyMs: Int?), unreachable, failed(exitCode: Int?) }
        let date: Date
        let result: Result
    }

    var written = 0
    var lastWrittenAt: Date?
    var sendFailures = 0
    var lastSendFailureAt: Date?
    var received = 0
    var lastReceivedAt: Date?
    var commands = 0
    var lastCommandAt: Date?
    var lastCheck: RecordedCheck?
    var notifications = 0
    var lastNotificationAt: Date?
    var lastLearningsSyncAt: Date?
    var lastRoute: ActivityEvent.Route?
    /// The device's name as most recently spelled in the log (the dictionary
    /// key is lowercased). Used for devices that appear only in history.
    var displayName: String?

    /// True when no counted activity was recorded (the name alone doesn't count).
    var isEmpty: Bool {
        var counted = self
        counted.displayName = nil
        return counted == DeviceHistory()
    }
}

/// Counts over a time window. Zero here means "the log covers this window and
/// recorded none", which the UI keeps distinct from "no log / not covered".
struct ActivityTotals: Equatable, Sendable {
    var writtenToPeers = 0
    var writtenLocally = 0
    var sendRetries = 0
    var sendFailures = 0
    var received = 0
    var handedToSession = 0
    var handOffFailures = 0
    var codexClaimed = 0
    var codexDelivered = 0
    var codexRetries = 0
    var codexDeadLettered = 0
    var commandsRun = 0
    var commandsSucceeded = 0
    var commandsNonZero = 0
    var commandsCouldNotRun = 0
    var notifications = 0
    var notificationFailures = 0
    var learningsRecorded = 0
    var learningsSyncs = 0
}

/// Honest description of what the read covered.
struct LogCoverage: Equatable, Sendable {
    var fileExists = false
    var fileSize: UInt64 = 0
    var modifiedAt: Date?
    var bytesRead = 0
    /// False when the byte budget or an unreadable file limited history.
    var readWholeFile = true
    /// Lines looked at (complete lines only).
    var linesExamined = 0
    /// Allowlisted events decoded.
    var recognisedEvents = 0
    /// Valid-looking lines whose event isn't on the allowlist (kept as counts only).
    var otherEvents = 0
    /// Lines that weren't usable JSON events, or were too long to read safely.
    var unreadableLines = 0
    /// Time of the oldest and newest complete line read.
    var windowStart: Date?
    var windowEnd: Date?
    /// Whether the previous rotation exists and how much contributed.
    var rotatedFileExists = false
    var rotatedBytesRead = 0
    /// Events dropped because more than `maxEvents` were recognised.
    var eventsBeyondCap = 0
    /// Lines per writer, including events we don't show.
    var linesByComponent: [ActivityEvent.Component: Int] = [:]
}

/// Everything the dashboard shows from the log, computed in one pass.
struct ActivityHistory: Equatable, Sendable {
    /// Newest first, capped at `maxEvents`.
    var events: [ActivityEvent] = []
    /// Newest first.
    var commands: [CommandRecord] = []
    var coverage = LogCoverage()
    var totalsInWindow = ActivityTotals()
    var totalsLast24Hours = ActivityTotals()
    /// Keyed by lowercased device name.
    var devices: [String: DeviceHistory] = [:]
    /// Newest receiver lifecycle event per kind (Claude Code, Codex, chime).
    var latestByKind: [ActivityEvent.Kind: ActivityEvent] = [:]
    /// When the read finished.
    var readAt = Date.distantPast

    func device(named name: String) -> DeviceHistory {
        devices[name.lowercased()] ?? DeviceHistory()
    }

    /// Every recorded step for one message id, oldest first. Correlation is by
    /// the producers' own recorded id, never by time.
    func timeline(forMessage id: String) -> [ActivityEvent] {
        events.filter { $0.messageID == id }.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }
}

// MARK: - Reader

struct ActivityLogReader: Sendable {
    /// Newest bytes read per refresh. The log rotates at 50 MB; a few MB of
    /// tail is days of activity on a busy Mac and decodes well under a second.
    static let defaultByteBudget = 6 << 20
    /// Producers cap context strings at ~2 KB, so real lines are small. A
    /// longer line is skipped rather than parsed.
    static let maxLineBytes = 64 << 10
    static let defaultMaxEvents = 5_000

    /// Cheap change detector: the dashboard re-reads only when this changes.
    fileprivate struct FileSignature: Equatable, Sendable {
        let size: UInt64
        let modified: Date?
        let fileNumber: UInt64?
    }

    struct Signature: Equatable, Sendable {
        fileprivate let current: FileSignature?
        fileprivate let rotated: FileSignature?
    }

    let fileURL: URL
    var byteBudget = ActivityLogReader.defaultByteBudget
    var maxEvents = ActivityLogReader.defaultMaxEvents

    init(fileURL: URL, byteBudget: Int = ActivityLogReader.defaultByteBudget, maxEvents: Int = ActivityLogReader.defaultMaxEvents) {
        self.fileURL = fileURL
        self.byteBudget = max(4_096, byteBudget)
        self.maxEvents = max(1, maxEvents)
    }

    private var rotatedURL: URL { fileURL.appendingPathExtension("1") }

    func signature() -> Signature {
        Signature(current: Self.fileSignature(at: fileURL), rotated: Self.fileSignature(at: rotatedURL))
    }

    private static func fileSignature(at url: URL) -> FileSignature? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular else { return nil }
        return FileSignature(
            size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
            modified: attributes[.modificationDate] as? Date,
            fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
    }

    /// Spend the byte budget on the current log first. When it is short
    /// (particularly just after rotation), fill the remainder from its predecessor.
    func read(now: Date = Date()) -> ActivityHistory {
        let signature = signature()
        let current = Self.readTail(fileURL, limit: byteBudget, signature: signature.current)
        let remaining = byteBudget - (current?.data.count ?? 0)
        let older = Self.readTail(rotatedURL, limit: remaining, signature: signature.rotated)
        var coverage = LogCoverage()
        coverage.rotatedFileExists = signature.rotated != nil
        coverage.rotatedBytesRead = older?.data.count ?? 0
        coverage.fileSize = (current?.size ?? signature.current?.size ?? 0)
            + (older?.size ?? signature.rotated?.size ?? 0)
        coverage.modifiedAt = [signature.current?.modified, signature.rotated?.modified].compactMap { $0 }.max()
        guard let first = older ?? current else {
            var empty = ActivityHistory()
            empty.coverage = coverage
            empty.readAt = now
            return empty
        }
        coverage.fileExists = true
        coverage.bytesRead = (older?.data.count ?? 0) + (current?.data.count ?? 0)
        coverage.readWholeFile = UInt64(coverage.bytesRead) == coverage.fileSize

        var data = first.data
        if older != nil, let current, !current.data.isEmpty {
            // A rotation and an append can overlap. Keep a partial last line
            // in the older file from corrupting the next file's first record.
            if let last = data.last, last != 0x0A { data.append(0x0A) }
            data.append(current.data)
        }
        return Self.decode(data, baseOffset: Int(first.start), startsMidLine: first.start > 0,
                           coverage: coverage, maxEvents: maxEvents, now: now)
    }

    private static func readTail(_ url: URL, limit: Int, signature: FileSignature?)
        -> (data: Data, start: UInt64, size: UInt64)? {
        guard signature != nil, limit > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            // Get the size of the file we actually opened in case it rotated
            // between the metadata check and open.
            let size = try handle.seekToEnd()
            let length = Int(min(UInt64(limit), size))
            let start = size - UInt64(length)
            try handle.seek(toOffset: start)
            let data = try handle.read(upToCount: length) ?? Data()
            return (data, start, size)
        } catch {
            return nil
        }
    }

    /// Pure decode of NDJSON bytes. `startsMidLine` drops the first partial
    /// line when the read began inside the file. Used directly by the tests.
    static func decode(
        _ data: Data,
        baseOffset: Int = 0,
        startsMidLine: Bool = false,
        coverage initialCoverage: LogCoverage = LogCoverage(),
        maxEvents: Int = defaultMaxEvents,
        now: Date = Date()
    ) -> ActivityHistory {
        var coverage = initialCoverage
        var decoded: [ActivityEvent] = []
        let dates = TimestampParser()
        let decoder = JSONDecoder()

        let bytes = [UInt8](data)
        var lineStart = 0
        var skipFirst = startsMidLine
        var index = 0
        while index <= bytes.count {
            // A line ends at "\n" or at the end of the buffer. The final piece
            // without a newline is only used when it is a complete JSON object
            // (the writer may be mid-append); otherwise it is ignored.
            let atEnd = index == bytes.count
            if !atEnd && bytes[index] != 0x0A {
                index += 1
                continue
            }
            let range = lineStart..<index
            let lineOffset = baseOffset + lineStart
            lineStart = index + 1
            index += 1

            if skipFirst {
                skipFirst = false
                continue
            }
            if range.isEmpty { continue }
            if atEnd && bytes[range.upperBound - 1] != UInt8(ascii: "}") { continue }

            coverage.linesExamined += 1
            if range.count > maxLineBytes {
                coverage.unreadableLines += 1
                continue
            }
            let line = bytes[range]

            // Window bounds from the cheap `ts` field of every complete line,
            // so coverage reflects the read even when nothing was allowlisted.
            if let tsText = QuickField.value(of: "ts", in: line), let date = dates.parse(tsText) {
                if coverage.windowStart == nil { coverage.windowStart = date }
                coverage.windowEnd = date
            }

            // Fast pre-filter: producers write compact JSON, so the event name
            // can be found without a full parse. A non-allowlisted name is
            // counted and skipped. If the quick scan fails (unusual
            // formatting), the full decoder below decides.
            let quickEvent = QuickField.value(of: "event", in: line)
            let quickComponent = QuickField.value(of: "component", in: line)
            if let quickEvent, ActivityEvent.Kind.byName[quickEvent] == nil {
                coverage.otherEvents += 1
                coverage.linesByComponent[componentNamed(quickComponent), default: 0] += 1
                continue
            }

            guard let wire = try? decoder.decode(RecordWire.self, from: Data(line)),
                  let eventName = wire.event else {
                coverage.unreadableLines += 1
                continue
            }
            let component = componentNamed(wire.component)
            coverage.linesByComponent[component, default: 0] += 1
            guard let kind = ActivityEvent.Kind.byName[eventName] else {
                coverage.otherEvents += 1
                continue
            }
            guard let tsText = wire.ts, let date = dates.parse(tsText) else {
                coverage.unreadableLines += 1
                continue
            }
            decoded.append(makeEvent(id: lineOffset, date: date, kind: kind, component: component,
                                     level: wire.level, context: wire.context))
        }

        coverage.recognisedEvents = decoded.count
        var history = ActivityHistory()
        history.readAt = now
        history.commands = buildCommands(from: decoded)
        history.devices = buildDevices(from: decoded)
        history.totalsInWindow = totals(of: decoded, commands: history.commands, since: nil)
        history.totalsLast24Hours = totals(of: decoded, commands: history.commands,
                                           since: now.addingTimeInterval(-86_400))
        for event in decoded {
            switch event.kind.category {
            case .receiver, .codexSetup, .chime, .pairing:
                history.latestByKind[event.kind] = event
            default:
                break
            }
        }
        if decoded.count > maxEvents {
            coverage.eventsBeyondCap = decoded.count - maxEvents
            decoded.removeFirst(decoded.count - maxEvents)
        }
        history.events = decoded.reversed()
        history.coverage = coverage
        return history
    }

    // MARK: Building one event

    private static func componentNamed(_ raw: String?) -> ActivityEvent.Component {
        guard let raw, let known = ActivityEvent.Component(rawValue: raw), known != .other else { return .other }
        return known
    }

    private static func makeEvent(
        id: Int, date: Date, kind: ActivityEvent.Kind, component: ActivityEvent.Component,
        level rawLevel: String?, context: ContextWire?
    ) -> ActivityEvent {
        let level: ActivityEvent.Level
        switch rawLevel?.lowercased() {
        case "error": level = .error
        case "warn", "warning": level = .warning
        default: level = .info
        }
        var event = ActivityEvent(id: id, date: date, kind: kind, component: component, level: level)
        guard let context else { return event }

        // Which context field names the other machine depends on the event.
        switch kind.category {
        case .outbound:
            event.peer = Validate.machine(context.to)
        case .inbound:
            event.peer = Validate.machine(context.from)
        default:
            event.peer = Validate.machine(context.machine)
        }

        event.target = Validate.target(context.target)
        event.replyTarget = Validate.target(context.fromTarget)
        event.messageID = Validate.identifier(context.msgID)
        event.operationID = Validate.identifier(context.operationID)
        event.codexAlias = Validate.alias(context.alias)
        event.messageType = {
            switch context.type {
            case "message": return .message
            case "reply": return .reply
            case "command": return .command
            case "response": return .response
            default: return nil
            }
        }()
        event.route = route(transport: context.transport, path: context.path)
        event.exitCode = Validate.int(context.exitCode, in: -1_000...1_000)
        event.durationMs = Validate.int(context.durationMs, in: 0...(7 * 86_400_000))
        event.latencyMs = Validate.int(context.latencyMs, in: 0...3_600_000)
        event.commandLength = Validate.int(context.commandLength, in: 0...10_000_000)
        event.contentLength = Validate.int(context.contentLength, in: 0...1_000_000_000)
        event.attempts = Validate.int(context.attempts, in: 0...1_000_000)
        event.maxAttempts = Validate.int(context.maxAttempts, in: 0...1_000_000)
        event.learningsPulled = Validate.int(context.pulled, in: 0...10_000_000)
        event.learningsPushed = Validate.int(context.pushed, in: 0...10_000_000)
        event.reachable = context.reachable
        event.replyExpected = context.replyExpected
        event.version = AppIdentity.cleanVersion(context.version)
        // Reasons only matter for Codex delivery outcomes; elsewhere the field
        // is free text and is ignored entirely.
        if kind == .codexDelivered || kind == .codexDeadLettered {
            event.reason = ActivityEvent.Reason.parse(context.reason)
        }
        return event
    }

    private static func route(transport: String?, path: String?) -> ActivityEvent.Route? {
        for raw in [transport, path] {
            switch raw?.lowercased() {
            case "lan": return .localNetwork
            case "internet": return .internet
            case "local": return .sameMac
            case "ssh": return .ssh
            default: continue
            }
        }
        return nil
    }

    // MARK: Aggregation

    /// Merges command events by recorded `operation_id` only (see CommandRecord).
    static func buildCommands(from events: [ActivityEvent]) -> [CommandRecord] {
        var records: [CommandRecord] = []
        var openByOperation: [String: Int] = [:]

        for event in events where event.kind.category == .command {
            let source: CommandRecord.Source = event.component == .cli ? .terminal : .agentTool
            switch event.kind {
            case .cliRunStarted, .toolRunStarted:
                let record = CommandRecord(
                    id: "start-\(event.id)",
                    source: source,
                    device: event.peer,
                    startedAt: event.date,
                    finishedAt: nil,
                    outcome: event.operationID == nil && event.kind == .cliRunStarted
                        ? .resultInSeparateEntry : .noResultRecorded,
                    durationMs: nil,
                    commandLength: event.commandLength,
                    operationID: event.operationID,
                    route: event.route
                )
                if let op = event.operationID {
                    openByOperation[op] = records.count
                }
                records.append(record)

            case .cliRunSucceeded, .cliRunFailed, .toolRunCompleted, .toolRunFailed:
                let outcome: CommandRecord.Outcome
                if let code = event.exitCode {
                    outcome = .exited(code)
                } else if event.kind == .cliRunSucceeded {
                    // `cli.run.done` is only written for exit 0.
                    outcome = .exited(0)
                } else {
                    outcome = .couldNotRun
                }
                if let op = event.operationID, let index = openByOperation.removeValue(forKey: op) {
                    records[index].finishedAt = event.date
                    records[index].outcome = outcome
                    records[index].durationMs = event.durationMs
                    if records[index].device == nil { records[index].device = event.peer }
                } else {
                    records.append(CommandRecord(
                        id: "end-\(event.id)",
                        source: source,
                        device: event.peer,
                        startedAt: nil,
                        finishedAt: event.date,
                        outcome: outcome,
                        durationMs: event.durationMs,
                        commandLength: nil,
                        operationID: event.operationID,
                        route: event.route
                    ))
                }
            default:
                break
            }
        }
        return records.sorted { $0.sortDate > $1.sortDate }
    }

    static func buildDevices(from events: [ActivityEvent]) -> [String: DeviceHistory] {
        var devices: [String: DeviceHistory] = [:]
        for event in events {
            guard let peer = event.peer else { continue }
            let key = peer.lowercased()
            var history = devices[key] ?? DeviceHistory()
            switch event.kind {
            case .writtenToInbox where event.route != .sameMac, .codexSendWritten:
                history.written += 1
                history.lastWrittenAt = event.date
            case .sendFailed, .codexSendFailed:
                history.sendFailures += 1
                history.lastSendFailureAt = event.date
            case .received, .codexClaimed:
                history.received += 1
                history.lastReceivedAt = event.date
            case .cliRunStarted, .toolRunStarted:
                history.commands += 1
                history.lastCommandAt = event.date
            case .cliRunSucceeded, .cliRunFailed, .toolRunCompleted, .toolRunFailed:
                // A result with no linked start still proves a command ran.
                if event.operationID == nil, event.component == .cli {
                    history.lastCommandAt = max(history.lastCommandAt ?? .distantPast, event.date)
                }
            case .statusOnline:
                history.lastCheck = .init(date: event.date, result: .reachable(latencyMs: event.latencyMs))
            case .statusOffline:
                history.lastCheck = .init(date: event.date, result: .unreachable)
            case .statusProbeError:
                history.lastCheck = .init(date: event.date, result: .failed(exitCode: event.exitCode))
            case .toolStatus:
                if let reachable = event.reachable, event.route != .sameMac {
                    history.lastCheck = .init(date: event.date,
                                              result: reachable ? .reachable(latencyMs: nil) : .unreachable)
                }
            case .notifyDone, .toolNotify:
                history.notifications += 1
                history.lastNotificationAt = event.date
            case .learningsSynced:
                history.lastLearningsSyncAt = event.date
            default:
                break
            }
            if let route = event.route, route != .sameMac { history.lastRoute = route }
            // Events arrive oldest first, so the newest spelling wins.
            history.displayName = peer
            devices[key] = history
        }
        return devices.filter { !$0.value.isEmpty }
    }

    static func totals(of events: [ActivityEvent], commands: [CommandRecord], since: Date?) -> ActivityTotals {
        var totals = ActivityTotals()
        for event in events {
            if let since, event.date < since { continue }
            switch event.kind {
            case .writtenToInbox:
                if event.route == .sameMac { totals.writtenLocally += 1 } else { totals.writtenToPeers += 1 }
            case .codexSendWritten: totals.writtenToPeers += 1
            case .sendRetried: totals.sendRetries += 1
            case .sendFailed, .localSendFailed, .codexSendFailed: totals.sendFailures += 1
            case .received: totals.received += 1
            case .handedToSession: totals.handedToSession += 1
            case .handOffFailed: totals.handOffFailures += 1
            case .codexClaimed: totals.codexClaimed += 1
            case .codexDelivered: totals.codexDelivered += 1
            case .codexRetrying: totals.codexRetries += 1
            case .codexDeadLettered: totals.codexDeadLettered += 1
            case .notifyDone, .toolNotify: totals.notifications += 1
            case .notifyFailed, .toolNotifyFailed: totals.notificationFailures += 1
            case .learningAdded, .toolLearningAdded: totals.learningsRecorded += 1
            case .learningsSynced: totals.learningsSyncs += 1
            default: break
            }
        }
        for record in commands {
            if let since, record.sortDate < since { continue }
            // Count each run once: by its start when there is one, otherwise
            // by its result (older terminal records keep the two apart).
            if record.startedAt != nil { totals.commandsRun += 1 }
            switch record.outcome {
            case .exited(0): totals.commandsSucceeded += 1
            case .exited: totals.commandsNonZero += 1
            case .couldNotRun: totals.commandsCouldNotRun += 1
            case .resultInSeparateEntry, .noResultRecorded: break
            }
        }
        return totals
    }
}

// MARK: - Wire shapes (allowlist)

/// Top-level record. `msg` (free text) and `machine` (this Mac's host name)
/// are deliberately NOT declared, so they are never decoded.
private struct RecordWire: Decodable {
    let ts: String?
    let component: String?
    let event: String?
    let level: String?
    let context: ContextWire?

    private enum CodingKeys: String, CodingKey { case ts, component, event, level, context }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ts = try? container.decodeIfPresent(String.self, forKey: .ts)
        component = try? container.decodeIfPresent(String.self, forKey: .component)
        event = try? container.decodeIfPresent(String.self, forKey: .event)
        level = try? container.decodeIfPresent(String.self, forKey: .level)
        // A context that isn't an object (or has odd values) only loses the
        // context, never the whole event.
        context = try? container.decodeIfPresent(ContextWire.self, forKey: .context)
    }
}

/// The ONLY context fields ever decoded. Notably absent on purpose:
/// `command`, `stderr`, `error`, `host`, `port`, `user`, `cwd`, `thread_id`,
/// `turn_id`, `title`, `tags`, `query`, `detail`, `pid`, `learning_id`.
private struct ContextWire: Decodable {
    let msgID: String?
    let to: String?
    let from: String?
    let target: String?
    let fromTarget: String?
    let type: String?
    let transport: String?
    let path: String?
    let machine: String?
    let operationID: String?
    let alias: String?
    let reason: String?
    let version: String?
    let exitCode: Double?
    let durationMs: Double?
    let latencyMs: Double?
    let commandLength: Double?
    let contentLength: Double?
    let attempts: Double?
    let maxAttempts: Double?
    let pulled: Double?
    let pushed: Double?
    let reachable: Bool?
    let replyExpected: Bool?

    private enum CodingKeys: String, CodingKey {
        case msgID = "msg_id"
        case to, from, target
        case fromTarget = "from_target"
        case type, transport, path, machine
        case operationID = "operation_id"
        case alias, reason, version
        case exitCode = "exit_code"
        case durationMs = "duration_ms"
        case latencyMs = "latency_ms"
        case commandLength = "command_length"
        case contentLength = "content_length"
        case attempts
        case maxAttempts = "max_attempts"
        case pulled, pushed, reachable
        case replyExpected = "reply_expected"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Every field is optional and type-checked on its own (`try?`): a
        // number where a string belongs drops that one field.
        func string(_ key: CodingKeys) -> String? { try? c.decodeIfPresent(String.self, forKey: key) }
        func number(_ key: CodingKeys) -> Double? { try? c.decodeIfPresent(Double.self, forKey: key) }
        func bool(_ key: CodingKeys) -> Bool? { try? c.decodeIfPresent(Bool.self, forKey: key) }
        msgID = string(.msgID)
        to = string(.to)
        from = string(.from)
        target = string(.target)
        fromTarget = string(.fromTarget)
        type = string(.type)
        transport = string(.transport)
        path = string(.path)
        machine = string(.machine)
        operationID = string(.operationID)
        alias = string(.alias)
        reason = string(.reason)
        version = string(.version)
        exitCode = number(.exitCode)
        durationMs = number(.durationMs)
        latencyMs = number(.latencyMs)
        commandLength = number(.commandLength)
        contentLength = number(.contentLength)
        attempts = number(.attempts)
        maxAttempts = number(.maxAttempts)
        pulled = number(.pulled)
        pushed = number(.pushed)
        reachable = bool(.reachable)
        replyExpected = bool(.replyExpected)
    }
}

// MARK: - Validation

/// Narrow shape checks for every kept value. Failing values are dropped.
enum Validate {
    /// Message ids (`msg-…`, UUIDs) and operation ids.
    static func identifier(_ raw: String?, maxLength: Int = 96) -> String? {
        guard let raw, !raw.isEmpty, raw.count <= maxLength else { return nil }
        let ok = raw.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "-_.:".unicodeScalars.contains(scalar))
        }
        return ok ? raw : nil
    }

    /// Bridge targets such as `claude-code/default`, `openclaw/alpha`,
    /// `codex/release-review`: the same character rules as the bridge's own
    /// `isValidTarget` (letters, digits, `_ . - /`, no `..`, no empty segment).
    static func target(_ raw: String?, maxLength: Int = 160) -> String? {
        guard let raw, !raw.isEmpty, raw.count <= maxLength,
              !raw.hasPrefix("/"), !raw.hasSuffix("/"),
              !raw.contains("//"), !raw.contains("..") else { return nil }
        let ok = raw.unicodeScalars.allSatisfy { scalar in
            CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
                || "_.-/".unicodeScalars.contains(scalar)
        }
        return ok ? raw : nil
    }

    /// A Codex alias is one target segment.
    static func alias(_ raw: String?) -> String? {
        guard let value = target(raw, maxLength: 96), !value.contains("/") else { return nil }
        return value
    }

    /// Machine names come from pairing config: arbitrary but short text.
    /// Reuses the menu's display cleaning (no control or bidi characters).
    static func machine(_ raw: String?) -> String? {
        guard let raw, raw.count <= 120 else { return nil }
        return DisplayText.clean(raw, maxLength: 60)
    }

    static func int(_ raw: Double?, in range: ClosedRange<Int>) -> Int? {
        guard let raw, raw.isFinite, raw == raw.rounded(),
              raw >= Double(range.lowerBound), raw <= Double(range.upperBound) else { return nil }
        return Int(raw)
    }
}

// MARK: - Helpers

/// ISO-8601 timestamps as the producers write them (with or without
/// fractional seconds). One instance per read, so no formatter is shared
/// across threads.
private final class TimestampParser {
    private let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    func parse(_ text: String) -> Date? {
        guard text.count <= 40 else { return nil }
        return fractional.date(from: text) ?? plain.date(from: text)
    }
}

/// Finds `"name":"value"` in a compact JSON line without parsing it. Used
/// only to skip uninteresting lines quickly and to read timestamps for the
/// coverage window; values longer than 64 bytes are ignored.
enum QuickField {
    static func value(of name: String, in line: ArraySlice<UInt8>) -> String? {
        let needle = Array("\"\(name)\":\"".utf8)
        guard line.count > needle.count else { return nil }
        var i = line.startIndex
        let last = line.endIndex - needle.count
        while i <= last {
            if line[i] == needle[0], line[i..<(i + needle.count)].elementsEqual(needle) {
                let valueStart = i + needle.count
                var j = valueStart
                while j < line.endIndex, line[j] != UInt8(ascii: "\""), line[j] != UInt8(ascii: "\\") {
                    j += 1
                    if j - valueStart > 64 { return nil }
                }
                guard j < line.endIndex, line[j] == UInt8(ascii: "\"") else { return nil }
                return String(decoding: line[valueStart..<j], as: UTF8.self)
            }
            i += 1
        }
        return nil
    }
}

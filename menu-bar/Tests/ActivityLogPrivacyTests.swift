// Regression guard for the dashboard's activity-log reader: privacy and decoding.
//
// Everything here is SYNTHETIC (no real log is read). Each record hides
// "SECRET" sentinels in fields the reader must never keep: message text,
// command text, stderr/error text, hosts, users, working folders, Codex thread
// ids and free-text reasons. The whole decoded history is then printed with
// String(reflecting:) and must contain no sentinel anywhere.
//
// Also checked: command start/result are joined ONLY by operation_id (old
// records stay separate and say so), Codex reasons keep only their code,
// partial/oversized/broken/non-allowlisted lines are counted honestly, and
// the file reader's byte budget drops the first partial line.
//
// Build + run (from the repository root; the app's @main file is left out):
//   xcrun swiftc -swift-version 5 -target arm64-apple-macos13.0 \
//     -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
//     $(ls menu-bar/Sources/*.swift | grep -v AgentBridgeMenuBarApp.swift) \
//     menu-bar/Tests/ActivityLogPrivacyTests.swift -o /tmp/activity-log-tests && /tmp/activity-log-tests

import Foundation

@main enum ActivityLogPrivacyCheck {
    static func main() {
        let lines: [String] = [
            // Outbound message: host + free-text msg must be dropped.
            #"{"ts":"2026-12-05T10:00:00.000Z","component":"mcp-server","machine":"SECRET-LOCALHOSTNAME","event":"message.send_start","level":"info","msg":"sending SECRET-MSG-TEXT","context":{"msg_id":"msg-aaa111","to":"Mac-mini","target":"claude-code/default","host":"SECRET-HOST.local","user":"SECRET-USER","path":"lan","content":"SECRET-BODY"}}"#,
            #"{"ts":"2026-12-05T10:00:01.000Z","component":"mcp-server","event":"message.send_retry","level":"warn","context":{"msg_id":"msg-aaa111","to":"Mac-mini","stderr":"SECRET-STDERR ssh: connect"}}"#,
            #"{"ts":"2026-12-05T10:00:02.000Z","component":"mcp-server","event":"message.delivered","level":"info","context":{"msg_id":"msg-aaa111","to":"Mac-mini","target":"claude-code/default","transport":"lan","content_length":42}}"#,
            // Inbound message with a body field the reader must ignore.
            #"{"ts":"2026-12-05T10:01:00.000Z","component":"mcp-server","event":"message.received","level":"info","context":{"msg_id":"msg-bbb222","from":"Mac-mini","from_target":"openclaw/default","type":"reply","content":"SECRET-INBOUND-BODY","content_length":7}}"#,
            #"{"ts":"2026-12-05T10:01:01.000Z","component":"mcp-server","event":"message.pushed_to_channel","level":"info","context":{"msg_id":"msg-bbb222","from":"Mac-mini"}}"#,
            // Agent-run command: new records carry operation_id → one joined row.
            #"{"ts":"2026-12-05T10:02:00.000Z","component":"mcp-server","event":"tool.bridge_run_command","level":"info","context":{"machine":"Mac-mini","command":"SECRET-COMMAND rm -rf","operation_id":"op-123","command_length":21,"cwd":"/Users/SECRET-CWD"}}"#,
            #"{"ts":"2026-12-05T10:02:02.000Z","component":"mcp-server","event":"tool.bridge_run_command.completed","level":"info","context":{"machine":"Mac-mini","operation_id":"op-123","exit_code":0,"duration_ms":1234,"stdout":"SECRET-STDOUT"}}"#,
            // Older agent-run command with no result at all.
            #"{"ts":"2026-12-05T10:03:00.000Z","component":"mcp-server","event":"tool.bridge_run_command","level":"info","context":{"machine":"Studio","command":"SECRET-OLD-COMMAND"}}"#,
            // Older Terminal run: start and result are NOT linked (no operation_id).
            #"{"ts":"2026-12-05T10:04:00.000Z","component":"cli","machine":"SECRET-HOSTNAME","event":"cli.run.start","level":"info","msg":"run SECRET-CLI-COMMAND","context":{"machine":"Mac-mini","path":"internet","command_length":9}}"#,
            #"{"ts":"2026-12-05T10:04:03.000Z","component":"cli","event":"cli.run.failed","level":"error","context":{"machine":"Mac-mini","exit_code":2,"stderr":"SECRET-CLI-STDERR"}}"#,
            // Agent-run command that couldn't start: error text dropped.
            #"{"ts":"2026-12-05T10:05:00.000Z","component":"mcp-server","event":"tool.bridge_run_command.failed","level":"error","context":{"machine":"Mac-mini","operation_id":"op-456","error":"SECRET-TOOL-ERROR"}}"#,
            // Codex outcomes: reason keeps only its code; thread id / cwd dropped.
            #"{"ts":"2026-12-05T10:06:00.000Z","component":"codex-channel","event":"codex.delivery_finalized","level":"info","context":{"alias":"release-review","msg_id":"msg-ccc333","thread_id":"SECRET-THREAD-ID","turn_id":"SECRET-TURN","reason":"turn_started","reply_expected":true,"from":"Mac-mini"}}"#,
            #"{"ts":"2026-12-05T10:07:00.000Z","component":"codex-channel","event":"codex.delivery_exhausted","level":"error","context":{"alias":"release-review","msg_id":"msg-ddd444","reason":"attempts_exhausted: SECRET-ERROR-DETAIL at /Users/SECRET-PATH","attempts":5,"max_attempts":5,"cwd":"/Users/SECRET-CWD2","from":"Mac-mini"}}"#,
            // Lifecycle event with a pid and a version.
            #"{"ts":"2026-12-05T10:08:00.000Z","component":"codex-channel","event":"codex.service_started","level":"info","context":{"pid":4242,"version":"4.14.0"}}"#,
            // Pairing record includes host/user/port: only the name may survive.
            #"{"ts":"2026-12-05T10:09:00.000Z","component":"cli","event":"cli.pair.done","level":"info","context":{"machine":"Studio","host":"SECRET-PAIR-HOST","user":"SECRET-PAIR-USER","port":22}}"#,
            // Not allowlisted → counted as "other", never decoded.
            #"{"ts":"2026-12-05T10:10:00.000Z","component":"mcp-server","event":"debug.dump_everything","level":"info","context":{"blob":"SECRET-DUMP"}}"#,
            // Broken JSON with an allowlisted-looking name → unreadable.
            #"{"ts":"2026-12-05T10:11:00.000Z","component":"mcp-server","event":"message.received","context":{"from": SECRET-BROKEN"#,
            // Invalid values are rejected by shallow validation.
            #"{"ts":"2026-12-05T10:12:00.000Z","component":"mcp-server","event":"message.delivered","level":"info","context":{"msg_id":"bad id with spaces SECRET-ID","to":"Mac-mini","target":"../SECRET-TRAVERSAL","exit_code":1.5}}"#,
        ]
        let oversized = #"{"ts":"2026-12-05T10:13:00.000Z","component":"mcp-server","event":"message.received","context":{"pad":""# +
            String(repeating: "x", count: ActivityLogReader.maxLineBytes + 10) + #""}}"#

        // A leading partial line (as if the read started mid-file).
        let partial = #"ontext":{"msg_id":"SECRET-PARTIAL"}}"#
        // A trailing piece without newline that isn't a complete object
        // (the writer may be mid-append) must be ignored, not counted.
        let trailing = #"{"ts":"2026-12-05T10:14:00.000Z","event":"message.rec"#
        let text = ([partial] + lines + [oversized]).joined(separator: "\n") + "\n" + trailing
        let now = ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z")!

        let history = ActivityLogReader.decode(Data(text.utf8), startsMidLine: true, now: now)

        // 1. No sentinel survives anywhere in the decoded model.
        let dump = String(reflecting: history)
        precondition(!dump.contains("SECRET"), "a private field leaked into the decoded history")

        // 2. Counts are honest.
        let coverage = history.coverage
        precondition(coverage.linesExamined == lines.count + 1, "lines examined: \(coverage.linesExamined)")
        precondition(coverage.otherEvents == 1, "other events: \(coverage.otherEvents)")
        precondition(coverage.unreadableLines == 2, "unreadable (broken + oversized): \(coverage.unreadableLines)")
        precondition(coverage.recognisedEvents == lines.count - 2, "recognised: \(coverage.recognisedEvents)")

        // 3. Messages: written-to-inbox is its own step; the timeline links by id.
        let timeline = history.timeline(forMessage: "msg-aaa111").map(\.kind)
        precondition(timeline == [.sendStarted, .sendRetried, .writtenToInbox], "timeline: \(timeline)")
        let written = history.events.first { $0.kind == .writtenToInbox && $0.messageID == "msg-aaa111" }!
        precondition(written.peer == "Mac-mini" && written.route == .localNetwork && written.contentLength == 42)
        let received = history.events.first { $0.kind == .received }!
        precondition(received.peer == "Mac-mini" && received.replyTarget == "openclaw/default" && received.messageType == .reply)
        // Invalid id/target/exit code are dropped, not shown.
        let invalid = history.events.first { $0.kind == .writtenToInbox && $0.messageID == nil }!
        precondition(invalid.target == nil && invalid.exitCode == nil)

        // 4. Commands: joined only by operation_id.
        let joined = history.commands.first { $0.operationID == "op-123" }!
        precondition(joined.outcome == .exited(0) && joined.durationMs == 1234 && joined.commandLength == 21)
        precondition(joined.startedAt != nil && joined.finishedAt != nil)
        let oldAgent = history.commands.first { $0.device == "Studio" }!
        precondition(oldAgent.outcome == .noResultRecorded)
        let cliStart = history.commands.first { $0.source == .terminal && $0.startedAt != nil }!
        precondition(cliStart.outcome == .resultInSeparateEntry, "old CLI start must not be guessed from time")
        let cliResult = history.commands.first { $0.source == .terminal && $0.startedAt == nil }!
        precondition(cliResult.outcome == .exited(2))
        let couldNotRun = history.commands.first { $0.operationID == "op-456" }!
        precondition(couldNotRun.outcome == .couldNotRun)
        precondition(history.commands.count == 5, "command rows: \(history.commands.count)")

        // 5. Codex: reason code only; alias kept (the user's own task name).
        let dead = history.events.first { $0.kind == .codexDeadLettered }!
        precondition(dead.reason == .attemptsExhausted && dead.codexAlias == "release-review" && dead.attempts == 5)
        let delivered = history.events.first { $0.kind == .codexDelivered }!
        precondition(delivered.reason == .startedNewTurn && delivered.replyExpected == true)
        precondition(history.latestByKind[.codexServiceStarted]?.version == "4.14.0")
        precondition(history.latestByKind[.paired]?.peer == "Studio")

        // 6. Device history (log only) and totals.
        let mini = history.device(named: "mac-mini")
        // Two written steps: msg-aaa111 and the record whose invalid fields were
        // dropped (the step itself is still valid).
        precondition(mini.written == 2 && mini.received >= 1 && mini.displayName == "Mac-mini",
                     "mini: \(mini)")
        precondition(history.totalsInWindow.writtenToPeers == 2, "written: \(history.totalsInWindow.writtenToPeers)")
        precondition(history.totalsInWindow.sendRetries == 1 && history.totalsInWindow.codexDeadLettered == 1)

        // 7. Same check through the real file reader, with a byte budget that
        //    starts the read mid-line, in a private temporary folder.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-bridge-dashboard-test-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("agent-bridge.log")
        // ~12 KB of older, non-allowlisted filler, then the five real steps.
        // The reader's smallest budget is 4 KB, so a 4 KB read must start
        // inside the filler, drop that partial line, and still see all five.
        let filler = (0..<120).map { index in
            #"{"ts":"2026-12-05T09:00:00.000Z","component":"cli","event":"debug.filler","context":{"n":\#(index),"pad":"SECRET-FILLER-0123456789"}}"#
        }
        let fileText = (filler + Array(lines[0...4])).joined(separator: "\n") + "\n"
        try! Data(fileText.utf8).write(to: file)

        let whole = ActivityLogReader(fileURL: file).read(now: now)
        precondition(whole.coverage.fileExists && whole.coverage.readWholeFile && !whole.coverage.rotatedFileExists)
        precondition(whole.coverage.recognisedEvents == 5, "whole-file events: \(whole.coverage.recognisedEvents)")
        precondition(whole.coverage.otherEvents == filler.count)

        let tail = ActivityLogReader(fileURL: file, byteBudget: 4_096).read(now: now)
        precondition(!tail.coverage.readWholeFile, "budget should start mid-file")
        precondition(tail.coverage.bytesRead == 4_096)
        precondition(tail.coverage.recognisedEvents == 5, "tail events: \(tail.coverage.recognisedEvents)")
        precondition(tail.coverage.linesExamined < filler.count + 5)
        precondition(!String(reflecting: tail).contains("SECRET"))

        // A call that straddles a rotation still has one start and result.
        let rotatedFile = folder.appendingPathComponent("agent-bridge.log.1")
        let rotatedText = (filler + [lines[5]]).joined(separator: "\n") + "\n"
        try! Data(rotatedText.utf8).write(to: rotatedFile)
        let currentText = lines[6] + "\n"
        try! Data(currentText.utf8).write(to: file)
        let rotatedTail = ActivityLogReader(fileURL: file, byteBudget: 4_096).read(now: now)
        precondition(rotatedTail.coverage.rotatedFileExists)
        precondition(rotatedTail.coverage.bytesRead == 4_096)
        precondition(rotatedTail.coverage.rotatedBytesRead == 4_096 - currentText.utf8.count)
        precondition(rotatedTail.commands.count == 1 && rotatedTail.commands[0].outcome == .exited(0))
        precondition(rotatedTail.commands[0].startedAt != nil && rotatedTail.commands[0].finishedAt != nil)

        let missing = ActivityLogReader(fileURL: folder.appendingPathComponent("absent.log")).read(now: now)
        precondition(!missing.coverage.fileExists && missing.events.isEmpty)

        print("Activity log privacy and decoding passed")
    }
}

// Regression guard for the dashboard's pure logic, with synthetic data only.
//
//   * Codex details: private fields in `codex status --json` (thread ids,
//     working folders, lease errors, retry error text) never become values.
//   * App identity: name/version come from the bundle and odd values are
//     refused rather than shown; Quit uses the same name.
//   * `agent-bridge version` parsing accepts only "agent-bridge <version>".
//   * Launch rule: user launch → window; login-item launch → menu bar only.
//   * Live vs. history: an unreachable device and a failed check are
//     different attention items; log-only devices are listed as such.
//   * Messages/commands filters and the copyable-command shell quoting.
//
// Build + run (from the repository root; the app's @main file is left out):
//   xcrun swiftc -swift-version 5 -target arm64-apple-macos13.0 \
//     -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
//     $(ls menu-bar/Sources/*.swift | grep -v AgentBridgeMenuBarApp.swift) \
//     menu-bar/Tests/DashboardLogicTests.swift -o /tmp/dashboard-logic-tests && /tmp/dashboard-logic-tests

import CoreServices
import Foundation

@main enum DashboardLogicCheck {
    @MainActor static func main() {
        let now = ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z")!

        // MARK: Codex details privacy
        let codexJSON = #"""
        {"channelVersion":"4.14.0",
         "service":{"running":true,"pid":999,"leaseVersion":"4.13.0","leasePath":"/Users/SECRET/lease","leaseError":"SECRET-LEASE-ERROR"},
         "bindings":[
           {"alias":"release-review","target":"codex/release-review","threadId":"SECRET-THREAD","cwd":"/Users/SECRET/work",
            "enabled":true,"pendingInbox":2,"staged":1,"rolloutFound":true,"rolloutMtime":"2026-12-05T11:30:00Z",
            "rolloutPath":"/Users/SECRET/rollout.jsonl","updatedAt":"2026-12-01T09:00:00Z",
            "policy":{"steering":true,"sandbox":"workspace-write","approvalPolicy":"never","cwd":"/Users/SECRET/policy"},
            "resumeRetry":{"phase":"backoff","attempts":3,"retryAt":1796472000000,"classifiedState":"thread_not_found","detail":"SECRET-RETRY-DETAIL","error":"SECRET-RETRY-ERROR"}},
           {"alias":"bad alias/with slash","enabled":false},
           {"alias":"paused-task","enabled":false,"pendingInbox":0,"staged":0,"rolloutFound":false}
         ],
         "unboundAliasDirs":[{"alias":"old-task","pending":4,"path":"/Users/SECRET/inbox"},{"alias":"empty","pending":0}],
         "deadLetterCount":1,
         "teardownPoison":"SECRET-POISON"}
        """#
        let details = CodexDetails.parse(Data(codexJSON.utf8))!
        precondition(!String(reflecting: details).contains("SECRET"), "Codex details leaked a private field")
        precondition(details.service == .running)
        precondition(details.receiverVersion == "4.14.0" && details.serviceVersion == "4.13.0" && details.serviceVersionDiffers)
        precondition(details.bindings.map(\.alias) == ["release-review", "paused-task"], "\(details.bindings.map(\.alias))")
        let task = details.bindings[0]
        precondition(task.waiting == 2 && task.staged == 1 && task.threadFound == true && task.sandbox == .workspaceWrite)
        precondition(task.approvals == .never && task.steering == true)
        precondition(task.retry?.phase == .backoff && task.retry?.attempts == 3 && task.retry?.cause == .threadNotFound)
        precondition(details.unbound.map(\.alias) == ["old-task"] && details.deadLetters == 1)
        precondition(DashboardPresenter.taskState(task).step == Copy.Dashboard.taskRetrying)
        precondition(DashboardPresenter.taskState(details.bindings[1]).step == Copy.Dashboard.taskThreadMissing)
        precondition(CodexDetails.parse(Data(#"{"bindings":[]}"#.utf8)) == nil, "service is required")

        // MARK: App identity
        let info: [String: Any] = ["CFBundleDisplayName": "Agent Bridge", "CFBundleShortVersionString": "0.2.0",
                                   "CFBundleVersion": "7"]
        precondition(AppIdentity.menuTitle(info: info) == "Agent Bridge 0.2.0")
        precondition(AppIdentity.versionDescription(info: info) == "Version 0.2.0 (7)")
        precondition(Copy.quit(AppIdentity.name(info: info)) == "Quit Agent Bridge")
        precondition(AppIdentity.menuTitle(info: ["CFBundleName": "Bridge"]) == "Bridge", "no version → name only")
        precondition(AppIdentity.name(info: nil) == Copy.appName)
        precondition(AppIdentity.version(info: ["CFBundleShortVersionString": "1.0 <script>"]) == nil)

        // MARK: CLI version parsing
        precondition(DashboardStore.parseVersion(Data("agent-bridge 4.14.0\n".utf8)) == "4.14.0")
        precondition(DashboardStore.parseVersion(Data("agent-bridge 4.14.0\nextra".utf8)) == nil)
        precondition(DashboardStore.parseVersion(Data("something else".utf8)) == nil)
        precondition(DashboardStore.parseVersion(Data("agent-bridge $(rm -rf ~)".utf8)) == nil)

        // MARK: Launch rule
        let core = AEEventClass(kCoreEventClass)
        let open = AEEventID(kAEOpenApplication)
        precondition(LaunchContext.shouldOpenWindow(eventClass: core, eventID: open, propData: nil))
        precondition(!LaunchContext.shouldOpenWindow(eventClass: core, eventID: open,
                                                     propData: OSType(keyAELaunchedAsLogInItem)))
        precondition(!LaunchContext.shouldOpenWindow(eventClass: nil, eventID: nil, propData: nil))
        precondition(!LaunchContext.shouldOpenWindow(eventClass: core, eventID: AEEventID(kAEOpenDocuments), propData: nil))

        // MARK: Live vs. history
        let devicesJSON = #"""
        {"localName":"Laptop","devices":[
          {"name":"Mac-mini","reachability":"unreachable","transport":"lan"},
          {"name":"Studio","reachability":"error"},
          {"name":"Desk","reachability":"reachable","transport":"internet","latencyMs":31}]}
        """#
        let snapshot = DeviceSnapshot.parse(Data(devicesJSON.utf8))!
        let devices = StatusStore.Probe<DeviceSnapshot>(value: snapshot, valueAt: now)
        let codex = StatusStore.Probe<CodexSummary>(value: CodexSummary.parse(Data(codexJSON.utf8)), valueAt: now)
        let log = [
            #"{"ts":"2026-12-05T11:00:00.000Z","component":"mcp-server","event":"message.send_failed","level":"error","context":{"msg_id":"msg-1","to":"Mac-mini"}}"#,
            #"{"ts":"2026-12-05T11:01:00.000Z","component":"mcp-server","event":"message.delivered","context":{"msg_id":"msg-2","to":"Old-Mac","transport":"lan"}}"#,
            #"{"ts":"2026-12-05T11:02:00.000Z","component":"mcp-server","event":"message.received","context":{"msg_id":"msg-3","from":"Desk"}}"#,
            #"{"ts":"2026-12-05T11:03:00.000Z","component":"mcp-server","event":"message.delivered","context":{"msg_id":"msg-4","to":"Laptop","transport":"local"}}"#,
            #"{"ts":"2026-12-05T11:04:00.000Z","component":"cli","event":"cli.run.failed","context":{"machine":"Desk","exit_code":255}}"#,
        ].joined(separator: "\n") + "\n"
        // decode() alone has no file behind it; say one exists, as read() would.
        var coverage = LogCoverage()
        coverage.fileExists = true
        let history = ActivityLogReader.decode(Data(log.utf8), coverage: coverage, now: now)

        let items = DashboardPresenter.attention(devices: devices, codex: codex, details: details,
                                                 history: history, now: now)
        let unreachable = items.first { $0.id == "device-Mac-mini" }!
        let couldNotCheck = items.first { $0.id == "device-Studio" }!
        precondition(unreachable.severity == .problem && unreachable.device == "Mac-mini")
        precondition(couldNotCheck.severity == .warning && couldNotCheck.title == Copy.Dashboard.attentionCouldNotCheck("Studio"),
                     "a failed check must not read as 'not reachable'")
        precondition(!items.contains { $0.device == "Desk" })
        precondition(items.contains { $0.id == "log-send-failures" && $0.destination == .messages })
        precondition(items.contains { $0.id == "codex-version" })
        precondition(items.first?.severity == .problem, "problems sort first")

        let rows = DeviceRowModel.rows(snapshot: snapshot, history: history)
        precondition(rows.map(\.name) == ["Laptop", "Mac-mini", "Studio", "Desk", "Old-Mac"], "\(rows.map(\.name))")
        precondition(rows.last?.live == nil && rows.last?.missingFromCompleteSnapshot == true,
                     "a complete snapshot can confirm the log-only device is unpaired")
        precondition(rows.first?.isLocal == true && rows.first?.name == "Laptop")
        precondition(rows.filter(\.isLocal).count == 1, "this Mac has one stable row")
        precondition(DeviceRowModel.rows(snapshot: nil, history: nil).first?.id == "local", "local row survives a missing probe")
        let waitingForProbe = DeviceRowModel.rows(snapshot: nil, history: history)
        precondition(waitingForProbe.count > 1 && waitingForProbe.allSatisfy { !$0.missingFromCompleteSnapshot },
                     "history alone cannot establish that a device is unpaired")

        let routes = [
            DeviceSnapshot.Device(name: "OldDesk", reachability: .unreachable, transport: .localNetwork, latencyMs: nil),
            DeviceSnapshot.Device(name: "Desk", reachability: .reachable, transport: .internet, latencyMs: 24),
            DeviceSnapshot.Device(name: "Desk Backup", reachability: .unreachable, transport: .internet, latencyMs: nil),
        ]
        precondition(PairedDevice.group(routes, groups: [:]).count == 3)
        let grouped = PairedDevice.group(routes, groups: ["Desk": ["OldDesk", "UnknownRoute"]])
        precondition(grouped.map(\.name) == ["Desk", "Desk Backup"])
        precondition(grouped.first?.routes.map(\.name) == ["Desk", "OldDesk"])
        precondition(grouped.first?.reachability == .reachable)

        let retained = DeviceRowModel.rows(snapshot: snapshot, history: history, groups: ["Desk": ["Old-Mac"]])
        let deskWithHistory = retained.first { $0.name == "Desk" }!
        precondition(retained.map(\.name) == ["Laptop", "Mac-mini", "Studio", "Desk"],
                     "a verified retired route cannot appear as a second device")
        precondition(deskWithHistory.retiredRoutes == ["Old-Mac"] && deskWithHistory.matches("old-mac"))
        precondition(deskWithHistory.live?.name == "Desk" && deskWithHistory.routes.map(\.name) == ["Desk"])
        let partialSnapshot = DeviceSnapshot(localName: snapshot.localName, devices: snapshot.devices, hiddenDeviceCount: 1)
        let partialRows = DeviceRowModel.rows(snapshot: partialSnapshot, history: history, groups: ["Desk": ["Old-Mac"]])
        precondition(partialRows.last?.name == "Old-Mac" && partialRows.last?.missingFromCompleteSnapshot == false,
                     "a capped snapshot cannot establish that a route retired")

        // MARK: Status menu navigation
        let status = StatusStore()
        let dashboard = DashboardStore(status: status)
        let local = MenuPresenter.headerRow(store: status, now: now)
        let peers = MenuPresenter.deviceRows(devices, now: now)
        precondition(local.destination == .device("local"))
        precondition(peers.map(\.destination) == [.device("Mac-mini"), .device("Studio"), .device("Desk")])
        let failedProbe = StatusStore.Probe<DeviceSnapshot>(value: snapshot, valueAt: now, failure: .notFound)
        precondition(MenuPresenter.deviceRows(failedProbe, now: now).first?.destination == .devices)
        let noDevices = StatusStore.Probe<DeviceSnapshot>()
        precondition(MenuPresenter.deviceRows(noDevices, now: now).first?.destination == .devices)
        dashboard.showStatusDestination(peers[0].destination)
        precondition(dashboard.selection == .devices && dashboard.selectedDevice == "Mac-mini")
        dashboard.showStatusDestination(local.destination)
        precondition(dashboard.selection == .devices && dashboard.selectedDevice == "local")
        dashboard.showStatusDestination(.devices)
        precondition(dashboard.selection == .devices && dashboard.selectedDevice == nil)
        let codexRows = MenuPresenter.codexRows(codex, now: now)
        precondition(codexRows.map(\.destination) == [.codex(.inbox), .codex(.delivery), .codex(.receiver)])
        for row in codexRows {
            dashboard.showStatusDestination(row.destination)
            guard case .codex(let section) = row.destination else { preconditionFailure("Expected Codex section") }
            precondition(dashboard.selection == .codex && dashboard.codexFocus?.section == section)
        }
        let lastFocus = dashboard.codexFocus
        dashboard.showStatusDestination(codexRows.last!.destination)
        precondition(dashboard.codexFocus != lastFocus, "reopening the same section requests fresh scrolling")
        dashboard.show(.codex)
        precondition(dashboard.codexFocus == nil, "ordinary sidebar navigation clears the menu focus")

        // MARK: Filters
        let sent = DashboardPresenter.messageEvents(history.events, scope: .sent, device: nil, search: "")
        precondition(sent.count == 3 && sent.allSatisfy { $0.kind.category == .outbound })
        let problems = DashboardPresenter.messageEvents(history.events, scope: .problems, device: nil, search: "")
        precondition(problems.map(\.messageID) == ["msg-1"])
        let desk = DashboardPresenter.messageEvents(history.events, scope: .all, device: "desk", search: "")
        precondition(desk.map(\.messageID) == ["msg-3"])
        let searched = DashboardPresenter.messageEvents(history.events, scope: .all, device: nil, search: "MSG-2")
        precondition(searched.map(\.messageID) == ["msg-2"])

        // Labels are presentation only. History still filters by the recorded bridge name.
        let labels = DeviceLabels(["DESK": "  Desk Mac  ", "Invalid": 23, "Empty": " "])
        precondition(labels.displayName(for: "Desk") == "Desk Mac")
        precondition(labels.displayName(for: "Invalid") == "Invalid")
        precondition(labels.displayName(for: "Empty") == "Empty")
        let named = DashboardPresenter.messageEvents(history.events, scope: .all, device: "Desk",
                                                     search: "Desk Mac", labels: labels)
        precondition(named.map(\.messageID) == ["msg-3"])
        precondition(named.first?.peer?.lowercased() == "desk")

        let failedCommands = DashboardPresenter.commands(history.commands, problemsOnly: true, device: "DESK")
        precondition(failedCommands.count == 1 && DashboardPresenter.outcome(failedCommands[0]).detail == Copy.Dashboard.exit255Hint)

        // MARK: Shell quoting for copyable commands
        precondition(ShellQuote.argument("Mac-mini") == "Mac-mini")
        precondition(ShellQuote.argument("Ethan's Mac") == #"'Ethan'\''s Mac'"#)
        precondition(ShellQuote.argument("$(touch x)") == "'$(touch x)'")

        // MARK: Formatting
        precondition(DashboardFormat.duration(milliseconds: 850) == "850 ms")
        precondition(DashboardFormat.duration(milliseconds: 4_200) == "4.2 s")
        precondition(DashboardFormat.duration(milliseconds: 184_000) == "3 min 4 s")
        precondition(DashboardFormat.shortID("msg-0123456789abcdef") == "msg-0123456789a…")

        print("Dashboard logic passed")
    }
}

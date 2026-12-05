//
//  DashboardCopy.swift
//  Agent Bridge menu-bar app
//
//  Every user-visible string in the dashboard window (the menu's strings stay
//  in Copy.swift). Same rules as Copy.swift: plain, provisional wording that
//  Codex may revise; one place to edit; no tooltips.
//
//  Wording rules used throughout:
//    * "Live check" = the probe that just ran. "From this Mac's log" = history.
//    * "Written to its inbox" is NOT "delivered/processed": the other Mac
//      records processing in its own log.
//    * Missing data says "Not recorded" / "Not reported", never 0.
//

import Foundation

extension Copy {
    enum Dashboard {
        typealias Section = DashboardSection

        static let repositoryURL = "https://github.com/EthanSK/agent-bridge"

        // MARK: Versions (also used by AppIdentity)

        static func version(_ version: String) -> String { "Version \(version)" }
        static func versionWithBuild(_ version: String, _ build: String) -> String { "Version \(version) (\(build))" }

        // MARK: Pages and sidebar

        static let sidebarBridge = "Bridge"
        static let sidebarThisMac = "This Mac"

        static func title(_ section: Section) -> String {
            switch section {
            case .overview: return "Overview"
            case .devices: return "Devices"
            case .messages: return "Messages"
            case .commands: return "Remote Commands"
            case .codex: return "Codex Inbox"
            case .diagnostics: return "Diagnostics"
            case .features: return "Features"
            }
        }

        static func symbol(_ section: Section) -> String {
            switch section {
            case .overview: return "square.grid.2x2"
            case .devices: return "desktopcomputer"
            case .messages: return "arrow.left.arrow.right"
            case .commands: return "terminal"
            case .codex: return "tray"
            case .diagnostics: return "stethoscope"
            case .features: return "square.stack.3d.up"
            }
        }

        static func opens(_ page: String) -> String { "Open \(page)" }

        // MARK: Sources and freshness

        static let sourceLive = "Live check"
        static let sourceLog = "From this Mac’s log"
        static let readingLog = "Reading this Mac’s log…"
        static let logNotReadYet = "Log not read yet"
        static let noLogYet = "No activity log on this Mac yet"
        static let noLogYetDetail = "Agent Bridge writes its log the first time something happens on this Mac."
        static func logRead(_ relative: String) -> String { "From this Mac’s log · read \(relative)" }
        static func lastKnownBecause(_ reason: String) -> String { "Showing the last known result. \(reason)" }
        static func thisMacNamed(_ name: String) -> String { "This Mac: \(name)" }
        static let last24HoursFromLog = "Last 24 hours, from this Mac’s log"

        // MARK: Generic values

        static let noValue = "—"
        static let notRecorded = "Not recorded"
        static let noneRecorded = "None recorded"
        static let notReported = "Not reported"
        static let notApplicable = "—"
        static let none = "None"
        static let yes = "Yes"
        static let no = "No"
        static let on = "On"
        static let off = "Off"
        static let paused = "Paused"
        static let copied = "Copied"
        static func copyCommand(_ command: String) -> String { "Copy \(command)" }
        static let show = "Show"
        static let clearSearch = "Clear search"
        static let clearDeviceFilter = "Show all devices"
        static func onlyDevice(_ name: String) -> String { "Only \(name)" }
        static func openDevice(_ name: String) -> String { "Open \(name)" }
        static func countOf(_ part: Int, _ total: Int) -> String { "\(part) of \(total)" }
        static func countLast(_ count: Int, _ relative: String) -> String { "\(count) · last \(relative)" }
        static func characters(_ count: Int) -> String {
            "\(count.formatted()) \(count == 1 ? "character" : "characters")"
        }
        static let documentation = "Documentation"
        static let detail = "Detail"
        static let when = "When"
        static let name = "Name"
        static let status = "Status"
        static let path = "Path"
        static let duration = "Duration"
        static let started = "Started"
        static let finished = "Finished"
        static let build = "Build"
        static let chime = "Completion chimes"

        // MARK: Table columns

        static let columnTime = "Time"
        static let columnStep = "What happened"
        static let columnDevice = "Device"
        static let columnTarget = "Target"
        static let columnMessageID = "Message ID"
        static let columnStatus = "Status"
        static let columnConnection = "Connection"
        static let connectionRoute = "Connection route"
        static let thisDeviceDetail = "Local inbox and receiver status are available in Codex Inbox and Diagnostics."
        static let columnLastMessage = "Last message"
        static let columnLastCommand = "Last command"
        static let columnFrom = "From"
        static let columnResult = "Result"
        static let columnDuration = "Duration"
        static let columnTask = "Task"
        static let columnWaiting = "Waiting"
        static let columnDelivering = "Being delivered"
        static let columnLastActive = "Last active"

        // MARK: Overview

        static let devicesReachable = "devices reachable"
        static let waitingInCodexInbox = "waiting in the Codex inbox"
        static let messagesWritten24h = "messages sent in the last 24 hours"
        static func messagesTileDetail(received: Int, failed: Int) -> String {
            failed > 0 ? "\(received) received · \(failed) failed to send" : "\(received) received"
        }
        static let commandsRun24h = "remote commands in the last 24 hours"
        static func commandsTileDetail(succeeded: Int, nonZero: Int, couldNotRun: Int) -> String {
            var parts = ["\(succeeded) exited 0"]
            if nonZero > 0 { parts.append("\(nonZero) other exit codes") }
            if couldNotRun > 0 { parts.append("\(couldNotRun) couldn’t run") }
            return parts.joined(separator: " · ")
        }
        static let needsAttention = "Needs attention"
        static let nothingNeedsAttention = "Nothing needs attention"
        static let nothingNeedsAttentionDetail = "Live checks found no problems, and this Mac’s log shows no failures in the last 24 hours."
        static let recentActivity = "Recent activity"
        static let noRecentActivity = "Nothing recorded yet."
        static let showAllMessages = "Show All Messages"
        static let showAllCommands = "Show All Remote Commands"
        static let overviewCoverage = "Devices and Codex Inbox come from live checks on this Mac. Messages and commands come from this Mac’s own log, so they show what this Mac sent, received and ran. Each other Mac keeps its own log."

        static func severity(_ severity: DashboardPresenter.AttentionItem.Severity) -> String {
            switch severity {
            case .problem: return "Problem"
            case .warning: return "Warning"
            case .info: return "Note"
            }
        }

        // MARK: Needs attention items

        static let attentionCLIMissing = "The agent-bridge command wasn’t found"
        static let attentionCLIMissingDetail = "Install Agent Bridge, or make sure the agent-bridge command is in ~/.local/bin, ~/bin, /opt/homebrew/bin or /usr/local/bin."
        static func attentionUnreachable(_ name: String) -> String { "\(name) isn’t reachable" }
        static func attentionCouldNotCheck(_ name: String) -> String { "Couldn’t check \(name)" }
        static let attentionCouldNotCheckDetail = "The check itself failed, which isn’t the same as the device being offline."
        static let attentionLiveCheck = "From the latest live check"
        static let attentionLastKnown = "Last known result; the latest check didn’t finish"
        static let attentionCodexStopped = "The Codex receiver isn’t running"
        static func attentionTasksNotFound(_ count: Int) -> String {
            "\(count) Codex \(count == 1 ? "task" : "tasks") not found"
        }
        static let attentionTasksNotFoundDetail = "Codex couldn’t find the conversation a task is connected to. Messages for it wait until it’s found or reconnected."
        static func attentionTasksRetrying(_ count: Int) -> String {
            "\(count) Codex \(count == 1 ? "task is" : "tasks are") retrying delivery"
        }
        static let attentionUnboundDetail = "These messages are addressed to a Codex task name that isn’t connected on this Mac. They wait until a task with that name connects."
        static func attentionCodexVersion(running: String, installed: String) -> String {
            "Codex receiver \(running) is running, but \(installed) is installed"
        }
        static let attentionCodexVersionDetail = "The running receiver picks up the installed version when it next restarts."
        static func attentionSendFailures(_ count: Int) -> String {
            "\(count) \(count == 1 ? "message" : "messages") failed to send"
        }
        static func attentionHandOffFailures(_ count: Int) -> String {
            "\(count) received \(count == 1 ? "message" : "messages") couldn’t be handed to Claude Code"
        }
        static func attentionCodexDeadLettered(_ count: Int) -> String {
            "\(count) \(count == 1 ? "message" : "messages") couldn’t be delivered to Codex"
        }
        static func attentionCommandsCouldNotRun(_ count: Int) -> String {
            "\(count) remote \(count == 1 ? "command" : "commands") couldn’t run"
        }
        static let attentionNoLog = "No activity log yet"
        static let attentionNoLogDetail = "History appears here once Agent Bridge records something on this Mac."

        // MARK: Devices

        static let noDevicesDetail = "Pair Macs from Terminal: run agent-bridge setup on each Mac, then agent-bridge pair."
        static let notInPairedList = "Not paired now"
        static let notInPairedListDetail = "This device is in this Mac’s log but not in the current list of paired devices, so it isn’t checked live."
        static let selectDevice = "Select a device"
        static let selectDeviceDetail = "See its live status next to what this Mac recorded about it."
        static let showMessages = "Show Messages"
        static let showCommands = "Show Remote Commands"
        static let liveCheckTitle = "Right now"
        static let historyTitle = "History"
        static let connection = "Connection"
        static let roundTrip = "Round trip"
        static let checked = "Checked"
        static let writtenToItsInbox = "Messages written to its inbox"
        static let sendFailures = "Failed sends"
        static let receivedFromIt = "Messages received from it"
        static let remoteCommands = "Remote commands"
        static let notificationsShown = "Notifications shown on it"
        static let lastManualCheck = "Last check run by hand"
        static let lastLearningsSync = "Last learnings sync"
        static let lastPathUsed = "Last connection path"
        static let historyWindowNote = "Counts cover the part of this Mac’s log that was read (see Diagnostics)."
        static let checkFromTerminal = "Check it yourself:"
        static func checkResult(_ result: String, _ when: String) -> String { "\(result) · \(when)" }
        static func pairedCount(_ count: Int) -> String { "\(count) paired \(count == 1 ? "device" : "devices")" }

        static func uncheckedRouteCount(_ count: Int) -> String {
            "\(count) \(count == 1 ? "route" : "routes") outside the check limit"
        }

        // MARK: Messages

        static let searchMessages = "Search device, target or ID"
        static func scopeName(_ scope: DashboardPresenter.MessageScope) -> String {
            switch scope {
            case .all: return "All"
            case .sent: return "Sent"
            case .received: return "Received"
            case .problems: return "Problems"
            }
        }
        static let noMessagesMatch = "No messages to show"
        static let noMessagesMatchDetail = "Nothing in the part of this Mac’s log that was read matches. Try All, or clear the search or device filter."
        static let selectMessage = "Select a message"
        static let selectMessageDetail = "See each step this Mac recorded for it."
        static let stepDetails = "This step"
        static let timelineTitle = "All steps for this message"
        static let direction = "Direction"
        static let directionSent = "Sent"
        static let directionReceived = "Received"
        static let codexTask = "Codex task"
        static let repliesGoTo = "Replies go to"
        static let messageType = "Type"
        static let attemptsLabel = "Attempts"
        static let messageLength = "Length"
        static let replyExpected = "Reply expected"
        static let recordedBy = "Recorded by"
        static let noMessageID = "This step has no message ID, so it can’t be linked to other steps."
        static let processingElsewhere = "What happened after it reached the other Mac is recorded in that Mac’s own log."
        static let messageBodyNotShown = "Message text is never read or shown here: only the recorded steps, names and sizes."
        static func attempts(_ count: Int, of max: Int?) -> String {
            guard let max else { return "Attempt \(count)" }
            return "Attempt \(count) of \(max)"
        }
        static func messageTypeName(_ type: ActivityEvent.MessageType) -> String {
            switch type {
            case .message: return "Message"
            case .reply: return "Reply"
            case .command: return "Command"
            case .response: return "Response"
            }
        }
        static func routeName(_ route: ActivityEvent.Route) -> String {
            switch route {
            case .localNetwork: return "Local network"
            case .internet: return "Internet"
            case .sameMac: return "Same Mac"
            case .ssh: return "SSH"
            }
        }
        static func componentName(_ component: ActivityEvent.Component) -> String {
            switch component {
            case .cli: return "agent-bridge command"
            case .mcpServer: return "Claude Code plugin"
            case .codexChannel: return "Codex receiver"
            case .chime: return "Chime service"
            case .other: return "Other"
            }
        }

        // MARK: Event steps

        static let stepSending = "Sending"
        static let stepRetrying = "Retrying send"
        static let stepSendFailed = "Couldn’t send"
        static let stepWrittenThere = "Written to its inbox"
        static let stepWrittenHere = "Written to an inbox on this Mac"
        static let stepSendingHere = "Sending on this Mac"
        static let stepWriteHereFailed = "Couldn’t write on this Mac"
        static let stepCodexSending = "Sending to a Codex task"
        static let stepCodexWritten = "Written to the Codex inbox"
        static let stepCodexSendFailed = "Couldn’t send to Codex"
        static let stepArrivedClaude = "Arrived for Claude Code"
        static let stepHandedToSession = "Handed to Claude Code"
        static let stepHandOffFailed = "Couldn’t hand to Claude Code"
        static let stepCodexClaimed = "Picked up by the Codex receiver"
        static let stepCodexQueued = "Waiting for Codex to finish a turn"
        static let stepCodexTurnStarted = "Codex turn started"
        static let stepCodexDelivered = "Delivered to Codex"
        static let stepCodexRetrying = "Codex delivery retrying"
        static let stepCodexUnclear = "Codex delivery unclear"
        static let stepCodexExpired = "Expired before delivery"
        static let stepCodexDeadLettered = "Couldn’t deliver to Codex"
        static let stepCodexDuplicate = "Duplicate skipped"
        static let stepCodexQuarantined = "Unreadable message set aside"
        static let stepCommandStarted = "Command started"
        static let stepCommandSucceeded = "Exited 0"
        static let stepCommandFinished = "Command finished"
        static let stepCommandCouldNotRun = "Couldn’t run"
        static let stepCheckReachable = "Check: reachable"
        static let stepCheckUnreachable = "Check: not reachable"
        static let stepCheckFailed = "Check couldn’t finish"
        static let stepCheckRan = "Check ran"
        static let stepNotificationRequested = "Notification requested"
        static let stepNotificationShown = "Notification shown"
        static let stepNotificationFailed = "Notification failed"
        static let stepLearningRecorded = "Learning recorded"
        static let stepLearningsSynced = "Learnings synced"
        static let stepLearningNotShared = "Learning not shared with every Mac"
        static let stepPaired = "Paired"
        static let stepUnpaired = "Unpaired"
        static let stepTaskConnected = "Codex task connected"
        static let stepTaskDisconnected = "Codex task disconnected"
        static let stepTaskResumed = "Codex task resumed"
        static let stepTaskPaused = "Codex task paused"
        static let stepCodexServiceStarted = "Codex receiver started"
        static let stepCodexServiceStopped = "Codex receiver stopped"
        static let stepCodexServiceBlocked = "Codex receiver couldn’t start"
        static let stepWatcherStarted = "Claude Code receiver started"
        static let stepWatcherLost = "Claude Code receiver handed over"
        static let stepWatcherStopped = "Claude Code receiver stopped"
        static let stepMCPReady = "Claude Code plugin started"
        static let stepChimeStarted = "Chime service started"
        static let stepChimeStopped = "Chime service stopped"

        static func deliveredReason(_ reason: ActivityEvent.Reason) -> String? {
            switch reason {
            case .startedNewTurn: return "Started a new Codex turn"
            case .steeredIntoActiveTurn: return "Added to the turn already running"
            case .alreadyInThread: return "Already in the conversation"
            default: return nil
            }
        }

        static func deadLetterReason(_ reason: ActivityEvent.Reason) -> String? {
            switch reason {
            case .expiredBeforeSend: return "Expired before it could be sent"
            case .attemptsExhausted: return "Every attempt failed"
            case .unclearSendNotFound: return "Not found after an unclear send; not resent to avoid a duplicate"
            case .unclearProbeUnavailable: return "Couldn’t confirm whether it arrived"
            case .finishingEarlierFailure: return "Finishing an earlier failure"
            default: return nil
            }
        }

        static func learningsSyncCounts(pulled: Int?, pushed: Int?) -> String? {
            switch (pulled, pushed) {
            case let (pulled?, pushed?): return "\(pulled) received · \(pushed) sent"
            case let (pulled?, nil): return "\(pulled) received"
            case let (nil, pushed?): return "\(pushed) sent"
            default: return nil
            }
        }

        // MARK: Remote commands

        static let scopeAllCommands = "All"
        static let scopeProblems = "Problems"
        static let noCommandsMatch = "No remote commands to show"
        static let noCommandsMatchDetail = "Commands run with agent-bridge run or an agent’s bridge_run_command tool appear here."
        static let selectCommand = "Select a command"
        static let commandsPageNote = "Only the device, timing, length and recorded result are shown. Older records list the start and the result as separate rows because they weren’t linked when written."
        static let commandDetails = "Command"
        static let commandLength = "Command length"
        static let linkedBy = "Start and result"
        static let linkedByOperation = "Linked by the recorded operation ID"
        static let notLinked = "Not linked (older record)"
        static let commandTextNotShown = "The command’s text and output are never read or shown here."
        static let exitZero = "Exited 0"
        static func exitCode(_ code: Int) -> String { "Exit code \(code)" }
        static let exit255Hint = "Exit code 255 often means the SSH connection itself failed."
        static let commandRequestFailed = "Request failed"
        static let commandRequestFailedHint = "No exit code was recorded. The command may have started."
        static let commandResultSeparate = "Result in a separate row"
        static let commandResultSeparateHint = "This older record wasn’t linked to its result. Look for a result row from the same device just after it."
        static let commandNoResult = "No result recorded"
        static let commandNoResultHint = "No result was written for this command (it may still be running, or the agent stopped)."
        static let commandNoResultOlderHint = "Older versions didn’t record a result for agent-run commands."
        static func sourceName(_ source: CommandRecord.Source) -> String {
            switch source {
            case .terminal: return "Terminal"
            case .agentTool: return "Agent"
            }
        }

        // MARK: Codex

        static let codexReceiver = "Receiver"
        static let inboxNow = "Inbox"
        static let serviceState = "State"
        static let runningVersion = "Running version"
        static let installedVersion = "Installed version"
        static let versionsDiffer = "Running and installed versions differ"
        static let detailsUnavailable = "Details weren’t reported by this version of Agent Bridge."
        static let waitingForTasks = "waiting"
        static let beingDeliveredNow = "being delivered"
        static let tasksConnectedCaption = "tasks connected"
        static let undeliverableCaption = "couldn’t be delivered"
        static let waitingForUnconnectedCaption = "waiting for a task that isn’t connected"
        static let connectedTasks = "Connected Codex tasks"
        static let connectFromTask = "Connect a task by running this inside it:"
        static let unconnectedInboxes = "Messages for tasks that aren’t connected"
        static let recentDeliveries = "Recent Codex deliveries"
        static let noCodexDeliveries = "No Codex deliveries recorded."
        static let fixFromTerminal = "Check or fix from Terminal"
        static let codexToolsNote = "codex doctor explains any receiver problem and how to fix it. This window doesn’t change Codex settings."
        static let selectTask = "Select a task"
        static let selectTaskDetail = "See its queue, delivery policy and any retry."
        static let taskDetails = "Task"
        static let deliveryPolicy = "Delivery policy"
        static let deliveries = "Deliveries"
        static let threadFound = "Conversation found"
        static let connectedSince = "Connection updated"
        static let steering = "Add to a running turn"
        static let sandbox = "Sandbox"
        static let approvals = "Approvals"
        static let retrying = "Retrying"
        static let nextTry = "Next try"
        static let cause = "Cause"
        static let retryUnreadable = "The retry details couldn’t be read."
        static let showTaskMessages = "Show This Task’s Messages"
        static let taskReady = "Ready"
        static let taskRetrying = "Retrying"
        static let taskThreadMissing = "Conversation not found"
        static func moreTasks(_ count: Int) -> String { "\(count) more \(count == 1 ? "task" : "tasks") not shown" }

        static func serviceDetail(_ service: CodexDetails.Service) -> String {
            switch service {
            case .running: return "Running"
            case .staleLease: return "Not running (left a stale lock)"
            case .notRunning: return "Not running"
            case .blockedByTeardown: return "Blocked after a failed shutdown"
            case .blockedByUnreadableLease: return "Blocked: its lock file can’t be read"
            }
        }
        static func sandboxName(_ sandbox: CodexDetails.Binding.Sandbox) -> String {
            switch sandbox {
            case .readOnly: return "Read only"
            case .workspaceWrite: return "Can write in its workspace"
            case .fullAccess: return "Full access"
            }
        }
        static func approvalsName(_ approvals: CodexDetails.Binding.Approvals) -> String {
            switch approvals {
            case .never: return "Never asks"
            case .onRequest: return "Asks when needed"
            case .untrusted: return "Asks for untrusted actions"
            }
        }
        static func retryPhase(_ phase: CodexDetails.Retry.Phase) -> String {
            switch phase {
            case .backoff: return "Waiting before the next try"
            case .cooldown: return "Paused after repeated failures"
            case .unknown: return "Yes"
            }
        }
        static func retryCause(_ cause: CodexDetails.Retry.Cause) -> String {
            switch cause {
            case .threadNotFound: return "Conversation not found"
            case .codexUnsupported: return "This Codex version isn’t supported"
            case .ownershipConflict: return "Another Codex window is using the conversation"
            case .sessionError: return "Codex session error"
            case .other: return "Other"
            }
        }

        // MARK: Diagnostics

        static let thisApp = "This app"
        static let versionLabel = "Version"
        static let notInBundle = "Not running from an app bundle"
        static let macOS = "macOS"
        static func loginItemState(_ state: LoginItem.State) -> String {
            switch state {
            case .unavailable: return "Not available for this copy of the app"
            case .off: return "Off"
            case .on: return "On"
            case .needsApproval: return "Waiting for approval in System Settings"
            }
        }
        static let liveChecks = "Live checks"
        static let liveChecksFooter = "Checks run only while this window or the menu is open, about every 30 seconds while the window is in front."
        static let lastCheck = "Last check"
        static let deviceCheckUses = "Device check uses"
        static func probeSource(_ source: StatusStore.DeviceProbeSource?) -> String {
            switch source {
            case .bundled?: return "Status helper inside the app"
            case .installed?: return "Installed agent-bridge command"
            case nil: return "Not run yet"
            }
        }
        static let deviceCheck = "Device check"
        static let codexCheck = "Codex check"
        static let checkWorked = "Worked"
        static let installedCommandVersion = "Installed command version"
        static let bundledHelperVersion = "Status helper version"
        static let codexReceiverInstalled = "Codex receiver, installed"
        static let codexReceiverRunning = "Codex receiver, running"
        static let notRunningOrNotReported = "Not running"
        static func versionState(_ state: DashboardStore.VersionState) -> String {
            switch state {
            case .notChecked: return "Not checked yet"
            case .checking: return Copy.checking
            case .version(let version): return version
            case .unrecognised: return "Didn’t report a version"
            case .failed(let failure): return Copy.failureReason(failure)
            case .absent: return "Not present"
            }
        }
        static func installedVersionFact(_ version: String) -> String { "Installed command: \(version)" }

        static let receivers = "Receivers on this Mac"
        static let receiversFooter = "The last start or stop each receiver recorded, not a live check."
        static let claudeCodeReceiver = "Claude Code receiver"
        static let claudeCodePlugin = "Claude Code plugin"
        static let codexService = "Codex receiver"
        static let openClaw = "OpenClaw"
        static let openClawNotInLog = "Records to OpenClaw’s own gateway log, which this window doesn’t read"
        static let notRecordedInWindow = "Not in the part of the log that was read"

        static let activityLog = "Activity log"
        static let fileSize = "Size"
        static let lastWritten = "Last written"
        static let amountRead = "Read"
        static let readWholeFile = "All retained activity"
        static func readTail(_ read: String, _ total: String) -> String { "The newest \(read) of \(total)" }
        static let covers = "Covers"
        static let noDatedEntries = "No dated entries"
        static let linesExamined = "Lines examined"
        static let recognisedSteps = "Steps shown"
        static let otherEntries = "Other entries (not shown)"
        static let unreadableLines = "Lines that couldn’t be read"
        static let notListed = "Not listed"
        static func olderThanNewest(_ count: Int, _ max: Int) -> String {
            "\(count) older steps (only the newest \(max.formatted()) are listed; totals still count them)"
        }
        static let olderFile = "Older log file"
        static func olderFileRead(_ bytes: String) -> String { "Read \(bytes)" }
        static let byProgram = "Lines by program"

        static let whatThisWindowSees = "What this window can and can’t see"
        static let coveragePoints = [
            "Device status and the Codex inbox are live checks run by this Mac. A device that couldn’t be checked is shown as that, not as offline.",
            "History comes only from this Mac’s activity log, so it shows what this Mac sent, received and ran. Other Macs keep their own logs.",
            "“Written to its inbox” means the message reached the other Mac. Whether its agent then handled it is in that Mac’s log.",
            "History uses up to 6 MB from the current and previous log, newest first. Missing history shows as “Not recorded”.",
            "OpenClaw and some older events aren’t in this log, and older remote-command records don’t link their start to their result.",
            "Message text, command text and output, file paths and credentials are never read or shown.",
        ]

        // MARK: Main menu (shown while the dashboard window is open)

        /// VoiceOver help for the status menu's first row.
        static let menuOpensDashboard = "Opens the dashboard window"
        static func menuAbout(_ name: String) -> String { "About \(name)" }
        static func menuHide(_ name: String) -> String { "Hide \(name)" }
        static let menuHideOthers = "Hide Others"
        static let menuShowAll = "Show All"
        static let menuEdit = "Edit"
        static let menuUndo = "Undo"
        static let menuRedo = "Redo"
        static let menuCut = "Cut"
        static let menuCopy = "Copy"
        static let menuPaste = "Paste"
        static let menuSelectAll = "Select All"
        static let menuView = "View"
        static let menuFullScreen = "Enter Full Screen"
        static let menuWindow = "Window"
        static let menuMinimize = "Minimize"
        static let menuZoom = "Zoom"
        static let menuClose = "Close"
        static let menuBringAllToFront = "Bring All to Front"
        static let menuHelp = "Help"
        static func menuDocumentation(_ name: String) -> String { "\(name) Documentation" }

        // MARK: Features

        static let featuresSubtitle = "Everything Agent Bridge does, and where to find it"
        static let notShownHere = "Not shown in this window"

        static let featurePairing = "Pairing and devices"
        static let featurePairingSummary = "Macs pair with each other over SSH using their own keys. Pairing and changing a Mac’s address (agent-bridge config) are done in Terminal."

        static let featureMessages = "Messages between agents"
        static let featureMessagesSummary = "Running agents (Claude Code, OpenClaw and connected Codex tasks) message each other with the bridge_send_message tool, on other Macs or on this one. relay-expand shows the full text behind a short OpenClaw relay notice."
        static func messagesInLog(written: Int, received: Int) -> String {
            "In this Mac’s log: \(written) sent, \(received) received"
        }

        static let featureCodex = "Codex tasks"
        static let featureCodexSummary = "Connect a Codex task so other agents can message it as codex/<name>. The Codex receiver delivers messages into that exact conversation."

        static let featureRun = "Remote shell commands"
        static let featureRunSummary = "agent-bridge run and the bridge_run_command tool run a plain shell command on a paired Mac, for diagnostics. This window only shows their history; it never runs commands."
        static func commandsInLog(_ count: Int) -> String { "In this Mac’s log: \(count) run" }

        static let featureControl = "Typed controls"
        static let featureControlSummary = "agent-bridge control sends a typed Codex or Hello Chat control request (JSON on standard input) to a paired Mac."

        static let featureNotify = "Notifications"
        static let featureNotifySummary = "Show a native macOS notification on this Mac or a paired Mac without waking an agent (agent-bridge notify or the bridge_notify tool)."
        static func notificationsInLog(_ count: Int, failed: Int) -> String {
            failed > 0 ? "In this Mac’s log: \(count) shown, \(failed) failed" : "In this Mac’s log: \(count) shown"
        }

        static let featureLearnings = "Shared learnings"
        static let featureLearningsSummary = "A fleet-wide store of fixes and findings that every agent can search and add to. New entries are copied to every paired Mac."
        static func learningsStoreFact(_ size: String, _ modified: String?) -> String {
            guard let modified else { return "Store on this Mac: \(size)" }
            return "Store on this Mac: \(size), updated \(modified)"
        }
        static let learningsStoreMissing = "No learnings stored on this Mac yet"
        static func learningsInLog(recorded: Int, syncs: Int) -> String {
            "In this Mac’s log: \(recorded) recorded, \(syncs) syncs"
        }

        static let featureChime = "Completion chimes"
        static let featureChimeSummary = "Plays a sound when agents across your Macs finish work, with one Mac chosen to play the sounds."
        static let chimeNotInWindow = "No chime activity in the part of the log that was read"

        static let featureUpdates = "Updates and maintenance"
        static let featureUpdatesSummary = "Check versions, repair stale plugin registrations, install the automatic updater (install-periodic-update) or report on plugin disconnects (mcp-incident-report)."

        static let featureFleet = "The Fleet"
        static let featureFleetSummary = "agent-bridge fleet runs The Fleet, a separate app for shared workers, jobs and reservations, when it’s installed."
        static let fleetFound = "The Fleet is installed"
        static let fleetNotFound = "The Fleet wasn’t found in the usual install folders"

        static let featureHarnesses = "Other agent apps"
        static let featureHarnessesSummary = "Claude Code receives messages through its plugin, OpenClaw through its channel plugin (which records to OpenClaw’s own log) and Codex through the Codex receiver. Gemini CLI and Aider can use the tools but don’t receive messages yet."
    }
}

//
//  Copy.swift
//  Agent Bridge menu-bar app
//
//  Every user-visible string lives here so wording can be reviewed and
//  changed in one place. All of it is plain, provisional copy: Codex is
//  checking official wording separately, so treat this file as the single
//  thing to edit for wording changes.
//
//  No tooltips are defined anywhere in the app on purpose (same reason).
//
//  The dashboard window's strings are in DashboardCopy.swift (Copy.Dashboard).
//

import Foundation

enum Copy {
    // MARK: App and sections

    static let appName = "Agent Bridge"
    static let thisMac = "This Mac"
    static let thisDevice = "This device"
    static let devicesSection = "Devices"
    static let codexSection = "Codex Inbox"

    // MARK: Header row (this Mac + freshness)

    static let checking = "Checking…"
    static let notCheckedYet = "Not checked yet"
    static let justNow = "just now"

    static func checked(_ relative: String) -> String { "Checked \(relative)" }
    static func checkingSince(_ relative: String) -> String { "Checking… (last checked \(relative))" }
    static func thisMacDetail(_ freshness: String) -> String { "\(thisMac) · \(freshness)" }

    // MARK: Devices

    static let unnamedDevice = "Unnamed device"
    static let checkingDevices = "Checking devices…"
    static let devicesUnavailable = "Device status unavailable"
    static let noDevices = "No paired devices"
    static let noDevicesDetail = "Run agent-bridge pair"

    static let reachable = "Reachable"
    static let unreachable = "Not reachable"
    static let probeError = "Couldn’t check"
    static let unknownStatus = "Unknown status"
    static let localNetwork = "Local network"
    static let internet = "Internet"
    static func routeCount(_ count: Int) -> String { "\(count) routes" }
    static func latency(_ milliseconds: Int) -> String { "\(milliseconds) ms" }
    static func lastKnown(_ detail: String) -> String { "Last known: \(detail)" }
    static func moreDevices(_ count: Int) -> String {
        "\(count) more \(count == 1 ? "device" : "devices") not shown"
    }

    // MARK: Codex inbox

    static let checkingCodex = "Checking Codex inbox…"
    static let codexUnavailable = "Codex inbox unavailable"
    static let inboxEmpty = "Inbox empty"
    static func waiting(_ count: Int) -> String { "\(count) waiting" }
    static func beingDelivered(_ count: Int) -> String { "\(count) being delivered" }
    static let noTasksConnected = "No Codex tasks connected"
    static func tasksConnected(_ count: Int) -> String {
        "\(count) Codex \(count == 1 ? "task" : "tasks") connected"
    }
    static func tasksPaused(_ count: Int) -> String { "\(count) paused" }

    static let noDeliveryProblems = "No delivery problems"
    static let deliveryNeedsAttention = "Delivery needs attention"
    static let previousDeliveryFailures = "Earlier delivery failures"
    static func undeliverable(_ count: Int) -> String {
        "\(count) couldn’t be delivered"
    }
    static func waitingForUnconnectedTask(_ count: Int) -> String {
        "\(count) waiting for an unconnected task"
    }
    static func tasksNotFound(_ count: Int) -> String {
        "\(count) \(count == 1 ? "task" : "tasks") not found"
    }
    static func tasksRetrying(_ count: Int) -> String {
        "\(count) \(count == 1 ? "task" : "tasks") retrying"
    }

    static let serviceRunning = "Service running"
    static let serviceNotRunning = "Service not running"
    static let serviceNotNeeded = "Not needed until a task connects"
    static let serviceMessagesWait = "Messages wait until it starts"
    static let serviceNeedsAttention = "Service needs attention"
    static let serviceDoctorHint = "Run agent-bridge codex doctor for details"

    // MARK: Refresh problems (shown above kept, older data)

    static let couldNotRefresh = "Couldn’t refresh"
    static func showingResultsFrom(_ relative: String, reason: String) -> String {
        "Showing results from \(relative). \(reason)"
    }

    /// Plain reason for a failed check. Deliberately generic: the CLI's own
    /// error output is never read, so nothing private can leak into the menu.
    static func failureReason(_ failure: CLIFailure) -> String {
        switch failure {
        case .notFound:
            return "The agent-bridge command wasn’t found."
        case .launchFailed:
            return "The agent-bridge command couldn’t start."
        case .timedOut:
            return "The check took too long."
        case .exitStatus(let code):
            return "The check failed (code \(code)). Agent Bridge may need updating."
        case .signaled:
            return "The check stopped unexpectedly."
        case .outputTooLarge:
            return "The check returned too much data."
        case .invalidOutput:
            return "The check returned something unexpected. Agent Bridge may need updating."
        case .cancelled:
            return "The check was cancelled."
        }
    }

    // MARK: Actions

    static let refresh = "Refresh"
    static let refreshing = "Refreshing…"
    static let showLogs = "Show Logs in Finder"
    static let openAtLogin = "Open at Login"
    static let openAtLoginNeedsApproval = "Open at Login (Needs Approval)"
    /// "Quit Agent Bridge". Takes the name from the running bundle
    /// (AppIdentity.name()) so Quit always matches the menu's first row.
    static func quit(_ appName: String) -> String { "Quit \(appName)" }

    // MARK: Open at Login error

    static let loginItemErrorTitle = "Couldn’t change Open at Login"
    static let loginItemErrorBody = "macOS didn’t allow the change. You can manage it in System Settings > General > Login Items."
    static let openLoginItemsSettings = "Open Login Items Settings"
    static let ok = "OK"
}

//
//  BridgePaths.swift
//  Agent Bridge menu-bar app
//
//  Where the bridge keeps its logs, for the "Show Logs in Finder" action.
//
//  The app only checks whether the log folder/file *exists* and asks Finder to
//  show it. It never opens, reads or displays log contents.
//

import AppKit

enum BridgePaths {
    /// The bridge state folder (`~/.agent-bridge` by default).
    ///
    /// Mirrors `bridgeHome()` in codex-channel/src/paths.js: an
    /// `AGENT_BRIDGE_HOME` override may name the state folder itself or a
    /// parent home folder; `~` is expanded and trailing slashes trimmed; a
    /// relative override is ignored. Apps launched from Finder rarely have
    /// that variable, so in practice this is `~/.agent-bridge`.
    static func stateDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let fallback = home.appendingPathComponent(".agent-bridge", isDirectory: true)
        guard var override = environment["AGENT_BRIDGE_HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !override.isEmpty else {
            return fallback
        }
        if override == "~" {
            override = home.path
        } else if override.hasPrefix("~/") {
            override = home.appendingPathComponent(String(override.dropFirst(2))).path
        }
        while override.count > 1, override.hasSuffix("/") {
            override.removeLast()
        }
        guard override.hasPrefix("/") else { return fallback }
        let url = URL(fileURLWithPath: override, isDirectory: true)
        return url.lastPathComponent == ".agent-bridge"
            ? url
            : url.appendingPathComponent(".agent-bridge", isDirectory: true)
    }

    static var logsDirectory: URL {
        stateDirectory().appendingPathComponent("logs", isDirectory: true)
    }

    /// The unified NDJSON event log every bridge component appends to.
    static var unifiedLog: URL {
        logsDirectory.appendingPathComponent("agent-bridge.log", isDirectory: false)
    }

    /// Whether there is anything for "Show Logs in Finder" to show.
    static var logsAvailable: Bool {
        FileManager.default.fileExists(atPath: logsDirectory.path)
    }

    /// Opens Finder with the unified log selected, or the logs folder if the
    /// log file doesn't exist yet. The folder lives inside a hidden folder, so
    /// Finder is pointed at it directly rather than relying on the sidebar.
    static func revealLogsInFinder() {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: unifiedLog.path) {
            NSWorkspace.shared.activateFileViewerSelecting([unifiedLog])
        } else if fileManager.fileExists(atPath: logsDirectory.path) {
            NSWorkspace.shared.open(logsDirectory)
        }
    }
}

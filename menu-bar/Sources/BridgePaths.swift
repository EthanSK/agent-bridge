//
//  BridgePaths.swift
//  Agent Bridge menu-bar app
//
//  Where the bridge keeps its logs and shared learnings.
//
//  The menu only checks whether the log folder/file *exists* and asks Finder
//  to show it. The dashboard additionally reads the unified log through
//  ActivityLogReader (bounded, allowlisted fields only) and looks at the
//  learnings store's size/date (file metadata, never its contents).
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

    /// Shared-context learnings store (`LEARNINGS_FILE` in the CLI). Only its
    /// metadata is ever read by the app.
    static var learningsStore: URL {
        stateDirectory()
            .appendingPathComponent("shared-context", isDirectory: true)
            .appendingPathComponent("learnings.ndjson", isDirectory: false)
    }

    /// Whether there is anything for "Show Logs in Finder" to show.
    static var logsAvailable: Bool {
        FileManager.default.fileExists(atPath: logsDirectory.path)
    }

    /// Opens Finder with the unified log selected, or the logs folder if the
    /// log file doesn't exist yet. The folder lives inside a hidden folder, so
    /// Finder is pointed at it directly rather than relying on the sidebar.
    ///
    /// Scope: only ever the bridge's own logs folder (or the log inside it),
    /// computed from `stateDirectory()`, never a path read from a log or a
    /// snapshot. The folder must really be a folder (not a file or a symlink
    /// pointing elsewhere) and the log a regular file, so this can't be used
    /// to open something else in Finder.
    static func revealLogsInFinder() {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard let folderAttributes = try? fileManager.attributesOfItem(atPath: logsDirectory.path),
              (folderAttributes[.type] as? FileAttributeType) == .typeDirectory,
              fileManager.fileExists(atPath: logsDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return }
        if let logAttributes = try? fileManager.attributesOfItem(atPath: unifiedLog.path),
           (logAttributes[.type] as? FileAttributeType) == .typeRegular {
            NSWorkspace.shared.activateFileViewerSelecting([unifiedLog])
        } else {
            NSWorkspace.shared.open(logsDirectory)
        }
    }
}

//
//  LoginItem.swift
//  Agent Bridge menu-bar app
//
//  "Open at Login" via the native ServiceManagement API (macOS 13+).
//
//  `SMAppService.mainApp` registers *this app bundle* as a login item; macOS
//  shows it under System Settings > General > Login Items, where the user can
//  also turn it off. No helper app or LaunchAgent plist is involved.
//
//  Requirements for it to work (Codex owns the bundle): a real .app bundle
//  with a bundle identifier (com.ethansk.agent-bridge), ideally installed in
//  /Applications and signed. A bare binary run from a build folder reports
//  `.unavailable` and the menu item is disabled.
//

import ServiceManagement

@MainActor
enum LoginItem {
    enum State: Equatable {
        /// Not running from an app bundle, so there is nothing to register.
        case unavailable
        case off
        case on
        /// Registered, but the user still has to allow it in System Settings.
        case needsApproval
    }

    static var state: State {
        guard Bundle.main.bundleIdentifier != nil else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled:
            return .on
        case .requiresApproval:
            return .needsApproval
        case .notRegistered, .notFound:
            return .off
        @unknown default:
            return .off
        }
    }

    /// Registers or unregisters the app. Throws whatever ServiceManagement
    /// throws (e.g. an unsigned build outside /Applications).
    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

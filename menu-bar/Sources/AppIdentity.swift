//
//  AppIdentity.swift
//  Agent Bridge menu-bar app
//
//  The app's user-facing name and installed version, read from the running
//  bundle's own Info.plist (never hard-coded), so the menu's first row, the
//  Quit item and the dashboard window always agree with what is installed.
//
//  Ethan's Coding Preferences rule: the FIRST menu row shows the app's
//  user-facing name and its actual installed version from its own running
//  bundle metadata, clicking it opens/shows the normal main window, and Quit
//  uses the same app name. This file is the single source for those strings.
//
//  A bare `swiftc` build run outside a bundle has no Info.plist values; then
//  the name falls back to `Copy.appName` and the version is simply absent
//  (we never invent one).
//

import Foundation

enum AppIdentity {
    /// Info.plist of the running bundle. A parameter on every function so the
    /// tests can pass synthetic dictionaries.
    static var mainInfo: [String: Any]? { Bundle.main.infoDictionary }

    /// `CFBundleDisplayName`, then `CFBundleName`, then the built-in name.
    static func name(info: [String: Any]? = mainInfo) -> String {
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = DisplayText.clean(info?[key] as? String, maxLength: 40) {
                return value
            }
        }
        return Copy.appName
    }

    /// Marketing version (`CFBundleShortVersionString`), e.g. "0.1.0".
    static func version(info: [String: Any]? = mainInfo) -> String? {
        cleanVersion(info?["CFBundleShortVersionString"] as? String)
    }

    /// Build number (`CFBundleVersion`), e.g. "3".
    static func build(info: [String: Any]? = mainInfo) -> String? {
        cleanVersion(info?["CFBundleVersion"] as? String)
    }

    /// First menu row: "Agent Bridge 0.1.0", or just the name without a bundle.
    static func menuTitle(info: [String: Any]? = mainInfo) -> String {
        guard let version = version(info: info) else { return name(info: info) }
        return "\(name(info: info)) \(version)"
    }

    /// "Version 0.1.0 (3)" for the dashboard; nil when the bundle has none.
    static func versionDescription(info: [String: Any]? = mainInfo) -> String? {
        guard let version = version(info: info) else { return nil }
        if let build = build(info: info), build != version {
            return Copy.Dashboard.versionWithBuild(version, build)
        }
        return Copy.Dashboard.version(version)
    }

    /// Version strings are shown verbatim, so accept only the characters a
    /// version can contain and a sane length; anything else is treated as
    /// "no version" rather than displayed.
    static func cleanVersion(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.+-_")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }
}

//
//  AgentBridgeMenuBarApp.swift
//  Agent Bridge menu-bar app — entry point.
//
//  A compact, native status menu for Agent Bridge (which paired devices are
//  reachable, the Codex inbox at a glance, a few safe actions) plus a full
//  dashboard window (DashboardWindowController) for everything else:
//  devices, message and remote-command history, the Codex inbox in detail,
//  diagnostics and a guide to every feature. Both are thin clients of the
//  installed `agent-bridge` CLI (`status --json`, `codex status --json`,
//  `version`) and this Mac's own activity log; the app starts no service of
//  its own and does nothing in the background while the menu and window are
//  closed.
//
//  When the dashboard window appears:
//    * the user opens the app (Finder, Launchpad, Spotlight)  → window
//    * the user opens it again while it's running              → window
//    * the menu's first row ("Agent Bridge <version>")         → window
//    * macOS starts it at login                                → menu bar only
//
//  Build (compile only; AppKit, SwiftUI and ServiceManagement, all system
//  frameworks, no third-party code; SwiftUI links automatically via `import`).
//  From the repository root:
//
//    swiftc -swift-version 5 -O \
//      -target arm64-apple-macos13.0 \
//      -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
//      -framework AppKit -framework ServiceManagement \
//      menu-bar/Sources/*.swift -o AgentBridge
//
//  (Repeat with -target x86_64-apple-macos13.0 and `lipo -create` for a
//  universal binary.) Entry point is the `@main` type below; with several
//  files and no main.swift, no -parse-as-library flag is needed.
//
//  Bundle layout expected at run time:
//    Agent Bridge.app/Contents/Info.plist          ← menu-bar/Info.plist
//    Agent Bridge.app/Contents/MacOS/AgentBridge   ← the binary above
//    Agent Bridge.app/Contents/Resources/MenuBarIcon.png (+ optional @2x)
//

import AppKit

@main
enum AgentBridgeMenuBarApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Belt and braces with LSUIElement in Info.plist: no Dock icon and no
        // app menu, even when the binary is run outside its bundle. The
        // dashboard switches to a normal app only while its window is open.
        app.setActivationPolicy(.accessory)
        // NSApplication.delegate is weak; keep ours alive for the app's life.
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: StatusStore?
    private var menuController: StatusMenuController?
    private var dashboard: DashboardWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One StatusStore feeds both the menu and the window, so they never
        // disagree and never probe twice.
        let store = StatusStore()
        self.store = store
        let dashboard = DashboardWindowController(store: DashboardStore(status: store))
        self.dashboard = dashboard
        menuController = StatusMenuController(store: store) { [weak dashboard] in
            dashboard?.show()
        }
        // Only visible while the window is open (the app is menu-bar-only
        // otherwise), but set once here.
        NSApp.mainMenu = dashboard.makeMainMenu()

        // Read the launch event before anything else changes it: a user
        // launch shows the window; a login-item launch stays in the menu bar,
        // and costs no network probes until the menu or window is opened.
        if LaunchContext.currentLaunchOpensWindow() {
            dashboard.show()
        }
    }

    /// The app is already running and the user opened it again (Finder,
    /// Launchpad, Spotlight, Dock): open, focus or restore the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        dashboard?.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Don't leave a half-finished probe behind when quitting.
        store?.cancelAll()
    }
}

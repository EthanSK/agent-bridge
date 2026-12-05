//
//  AgentBridgeMenuBarApp.swift
//  Agent Bridge menu-bar app — entry point.
//
//  A compact, native status menu for Agent Bridge: which paired devices are
//  reachable, the Codex inbox at a glance, and a few safe actions. It is a
//  thin client of the installed `agent-bridge` CLI (`status --json` and
//  `codex status --json`); it starts no service of its own and does nothing
//  in the background while its menu is closed.
//
//  Build (compile only; AppKit + ServiceManagement, both system frameworks,
//  no third-party code). From the repository root:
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
        // app menu, even when the binary is run outside its bundle.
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = StatusStore()
        self.store = store
        menuController = StatusMenuController(store: store)
        // No refresh at launch: the first check happens when the menu is
        // first opened, so launching at login costs no network probes.
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        menuController?.openFromApplications()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Don't leave a half-finished probe behind when quitting.
        store?.cancelAll()
    }
}

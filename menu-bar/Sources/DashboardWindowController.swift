//
//  DashboardWindowController.swift
//  Agent Bridge menu-bar app
//
//  The dashboard window (one, reused), the app's main menu, and the launch
//  rule that decides whether to show the window at startup.
//
//  Window lifecycle:
//    show()                 → created on first use (then kept, never released),
//                             de-minimised, brought to front, app activated.
//                             The app stays a menu-bar accessory while open.
//    key / resign key /
//    minimise / occlusion   → DashboardStore.windowStateChanged(visible:key:)
//                             so refreshes run only while it's on screen
//    windowWillClose        → dashboard refreshes stop when it closes.
//
//  Launch rule (LaunchContext):
//    opened by the user (Finder, Launchpad, Spotlight, `open`) → show window
//    started by macOS as a login item                          → menu bar only
//    already running and opened again                          → AppDelegate's
//                                   applicationShouldHandleReopen → show()
//

import AppKit
import SwiftUI

// MARK: - Launch rule

enum LaunchContext {
    /// Pure decision (unit-tested): show the window for a user launch, not a
    /// login-item launch. A launch with no Apple event at all (e.g. the binary
    /// run directly from Terminal while developing) also stays in the menu bar.
    ///
    /// macOS marks login-item launches by putting `keyAELaunchedAsLogInItem`
    /// in the open-application event's `keyAEPropData` parameter.
    /// NEEDS LIVE CHECK (Codex): confirm SMAppService.mainApp launches carry
    /// that marker on the supported macOS versions.
    static func shouldOpenWindow(eventClass: AEEventClass?, eventID: AEEventID?, propData: OSType?) -> Bool {
        guard eventClass == AEEventClass(kCoreEventClass), eventID == AEEventID(kAEOpenApplication) else {
            return false
        }
        return propData != OSType(keyAELaunchedAsLogInItem)
    }

    /// Reads the event that launched the app. Valid inside
    /// applicationDidFinishLaunching (the open-application event is current).
    @MainActor
    static func currentLaunchOpensWindow() -> Bool {
        // An installation can reactivate the menu without taking focus.
        // Subsequent user opens still go through applicationShouldHandleReopen.
        guard !ProcessInfo.processInfo.arguments.contains("--menu-only") else { return false }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let propData = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        return shouldOpenWindow(eventClass: event?.eventClass, eventID: event?.eventID, propData: propData)
    }
}

// MARK: - Window controller

@MainActor
final class DashboardWindowController: NSObject, NSWindowDelegate {
    /// Saved window position/size (UserDefaults key used by AppKit).
    static let frameAutosaveName = "AgentBridgeDashboardWindow"
    static let defaultSize = NSSize(width: 1000, height: 660)
    static let minimumSize = NSSize(width: 760, height: 480)

    let store: DashboardStore
    private var window: NSWindow?

    init(store: DashboardStore) {
        self.store = store
        super.init()
    }

    var isWindowVisible: Bool { window?.isVisible == true }

    /// Opens, focuses or restores the one dashboard window.
    func show(section: DashboardSection? = nil) {
        if let section { store.show(section) }
        let window = self.window ?? makeWindow()
        self.window = window

        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        store.windowWillAppear()
        reportState()
    }

    func showFromStatusMenu(_ destination: StatusDestination?) {
        if let destination { store.showStatusDestination(destination) }
        show()
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: DashboardRootView(store: store))
        // Let SwiftUI set only the minimum size; the user is free to make the
        // window bigger (the default would also pin it to SwiftUI's ideal size).
        hosting.sizingOptions = [.minSize]

        let window = DashboardWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        window.title = AppIdentity.name()
        window.contentMinSize = Self.minimumSize
        // Kept for reuse: closing hides it, reopening shows the same window.
        window.isReleasedWhenClosed = false
        // No state restoration: the app decides when to show the window.
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.setContentSize(Self.defaultSize)
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
        window.delegate = self
        return window
    }

    // MARK: Visibility → refresh policy

    private func reportState() {
        guard let window else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        store.windowStateChanged(visible: visible, key: window.isKeyWindow)
    }

    func windowDidBecomeKey(_ notification: Notification) { reportState() }
    func windowDidResignKey(_ notification: Notification) { reportState() }
    func windowDidMiniaturize(_ notification: Notification) { reportState() }
    func windowDidChangeOcclusionState(_ notification: Notification) { reportState() }

    func windowDidDeminiaturize(_ notification: Notification) {
        store.windowWillAppear()
        reportState()
    }

    func windowWillClose(_ notification: Notification) {
        store.windowStateChanged(visible: false, key: false)
    }

    // MARK: Main menu

    /// Keyboard commands for the dashboard window. Standard items target the
    /// first responder (AppKit routes them); dashboard items target self.
    func makeMainMenu() -> NSMenu {
        let name = AppIdentity.name()
        let D = DashCopy.self
        let main = NSMenu()

        // App menu
        let app = NSMenu(title: name)
        app.addItem(withTitle: D.menuAbout(name),
                    action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: D.menuHide(name), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(withTitle: D.menuHideOthers,
                                     action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: D.menuShowAll, action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: Copy.quit(name), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenuItem(app))

        // Edit menu: Copy / Select All for selectable text, Cut/Paste/Undo for
        // the search field.
        let edit = NSMenu(title: D.menuEdit)
        edit.addItem(withTitle: D.menuUndo, action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: D.menuRedo, action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: D.menuCut, action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: D.menuCopy, action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: D.menuPaste, action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: D.menuSelectAll, action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenuItem(edit))

        // View menu: Refresh and one shortcut per page (⌘1…⌘7, sidebar order).
        let view = NSMenu(title: D.menuView)
        let refresh = view.addItem(withTitle: Copy.refresh, action: #selector(refreshFromMenu(_:)), keyEquivalent: "r")
        refresh.target = self
        view.addItem(.separator())
        for (index, section) in DashboardSection.allCases.enumerated() {
            let item = view.addItem(withTitle: D.title(section), action: #selector(showSectionFromMenu(_:)),
                                    keyEquivalent: "\(index + 1)")
            item.target = self
            item.tag = index
        }
        view.addItem(.separator())
        let fullScreen = view.addItem(withTitle: D.menuFullScreen,
                                      action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        main.addItem(submenuItem(view))

        // Window menu (AppKit adds the window list).
        let windowMenu = NSMenu(title: D.menuWindow)
        windowMenu.addItem(withTitle: D.menuMinimize, action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: D.menuZoom, action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: D.menuClose, action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: D.menuBringAllToFront,
                           action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        main.addItem(submenuItem(windowMenu))
        NSApp.windowsMenu = windowMenu

        // Help menu: the public documentation (opens in the browser).
        let help = NSMenu(title: D.menuHelp)
        let docs = help.addItem(withTitle: D.menuDocumentation(name), action: #selector(openDocumentation(_:)),
                                keyEquivalent: "")
        docs.target = self
        main.addItem(submenuItem(help))
        NSApp.helpMenu = help

        return main
    }

    private func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @objc private func refreshFromMenu(_ sender: Any?) {
        store.refreshAll()
    }

    @objc private func showSectionFromMenu(_ sender: NSMenuItem) {
        let sections = DashboardSection.allCases
        guard sections.indices.contains(sender.tag) else { return }
        show(section: sections[sender.tag])
    }

    @objc private func openDocumentation(_ sender: Any?) {
        if let url = URL(string: DashCopy.repositoryURL + "#readme") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The accessory app has no global menu. Give its focused window access to
/// the same AppKit commands without promoting the app into the Dock.
private final class DashboardWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.contains(.command) else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) == true
    }
}

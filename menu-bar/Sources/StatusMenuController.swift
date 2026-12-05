//
//  StatusMenuController.swift
//  Agent Bridge menu-bar app
//
//  The menu-bar icon and its menu.
//
//  Why a plain NSMenu (not a popover or window): a native status menu gets
//  arrow-key navigation, VoiceOver, light/dark appearance, Escape to close
//  and automatic scrolling for long lists from macOS itself, and opening it
//  doesn't pull keyboard focus away from the app the user is working in.
//  Status rows are non-interactive. They draw their own labels and symbols
//  because AppKit dims and can remove the artwork from a disabled title.
//
//  First row (Ethan's Coding Preferences rule): the app's name and installed
//  version from its own bundle ("Agent Bridge 0.1.0", AppIdentity). It is the
//  one clickable row at the top and opens/focuses the dashboard window; Quit
//  uses the same name. The rest of the menu stays a quick summary.
//
//  Lifecycle:
//    menuWillOpen → read login-item/logs state, ask the store to refresh,
//                   start the 5-second tick (relative times + cadence)
//    tick         → store.refreshIfDue(), re-render
//    store change → re-render (live, even while the menu is open)
//    menuDidClose → stop the tick; nothing runs in the background
//

import AppKit

@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    /// Height the bundled template icon is scaled to. 18 pt is the usual
    /// glyph height inside the 22–24 pt menu bar; adjust if the final
    /// artwork is drawn with its own padding.
    private static let iconPointHeight: CGFloat = 18
    /// How often an open menu re-renders and checks whether a refresh is due.
    private static let tickInterval: TimeInterval = 5

    private let store: StatusStore
    /// Opens/focuses the dashboard window (DashboardWindowController.show).
    private let openDashboard: () -> Void
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var tickTimer: Timer?

    // Fixed items. Dynamic rows are inserted directly after the two section
    // headers and tracked in `deviceItems` / `codexItems`.
    private let appItem = NSMenuItem(title: AppIdentity.menuTitle(), action: nil, keyEquivalent: "")
    private let headerItem = NSMenuItem()
    private let devicesHeader = StatusMenuController.sectionHeader(Copy.devicesSection)
    private let codexHeader = StatusMenuController.sectionHeader(Copy.codexSection)
    private var deviceItems: [NSMenuItem] = []
    private var codexItems: [NSMenuItem] = []
    private let refreshItem = NSMenuItem(title: Copy.refresh, action: nil, keyEquivalent: "r")
    private let logsItem = NSMenuItem(title: Copy.showLogs, action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: Copy.openAtLogin, action: nil, keyEquivalent: "")
    private let quitItem = NSMenuItem(title: Copy.quit(AppIdentity.name()), action: nil, keyEquivalent: "q")

    init(store: StatusStore, openDashboard: @escaping () -> Void) {
        self.store = store
        self.openDashboard = openDashboard
        super.init()
        configureStatusButton()
        buildMenu()
        // StatusStore supports several observers (this menu + the dashboard).
        store.observe { [weak self] in self?.render() }
    }

    // Opening the app again from Applications now shows the dashboard window
    // (AppDelegate.applicationShouldHandleReopen), so the old "pop the menu
    // up at the mouse" fallback is gone.

    // MARK: Setup

    private func configureStatusButton() {
        // Remembers the icon's position if the user ⌘-drags it.
        statusItem.autosaveName = "AgentBridgeStatusItem"
        if let button = statusItem.button {
            if let image = Self.menuBarIcon() {
                button.image = image
                button.imagePosition = .imageOnly
            } else {
                // Last resort if neither the bundled PNG nor any symbol loads.
                button.title = "AB"
            }
            button.setAccessibilityLabel(Copy.appName)
        }
        statusItem.menu = menu
    }

    /// The bundled `MenuBarIcon.png` (Codex supplies the artwork), falling
    /// back to SF Symbols when it's missing (e.g. a bare `swiftc` build).
    ///
    /// `Bundle.image(forResource:)` also picks up a `MenuBarIcon@2x.png`
    /// alongside. The image is marked as a template so macOS tints it for
    /// light/dark menu bars and the highlighted state. It is scaled to
    /// `iconPointHeight` because a PNG saved at 72 dpi reports its pixel size
    /// as points (a 36 px asset would otherwise draw 36 pt tall).
    static func menuBarIcon() -> NSImage? {
        if let bundled = Bundle.main.image(forResource: "MenuBarIcon"), bundled.size.height > 0 {
            let scale = iconPointHeight / bundled.size.height
            bundled.size = NSSize(width: bundled.size.width * scale, height: iconPointHeight)
            bundled.isTemplate = true
            bundled.accessibilityDescription = Copy.appName
            return bundled
        }
        // `point.3.connected.trianglepath.dotted` is SF Symbols 4 (macOS 13);
        // `network` is the older fallback.
        for name in ["point.3.connected.trianglepath.dotted", "network"] {
            if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: Copy.appName) {
                symbol.isTemplate = true
                return symbol
            }
        }
        return nil
    }

    private func buildMenu() {
        // We set isEnabled ourselves: status rows stay disabled (not
        // clickable), actions stay enabled.
        menu.autoenablesItems = false
        menu.delegate = self

        // First row: "<App name> <version>", opens the dashboard window.
        appItem.target = self
        appItem.action = #selector(openDashboardFromMenu(_:))
        appItem.isEnabled = true
        appItem.setAccessibilityHelp(DashCopy.menuOpensDashboard)
        menu.addItem(appItem)
        menu.addItem(.separator())

        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())
        menu.addItem(devicesHeader)
        menu.addItem(.separator())
        menu.addItem(codexHeader)
        menu.addItem(.separator())

        refreshItem.target = self
        refreshItem.action = #selector(refreshNow(_:))
        refreshItem.keyEquivalentModifierMask = [.command]
        menu.addItem(refreshItem)

        logsItem.target = self
        logsItem.action = #selector(showLogs(_:))
        menu.addItem(logsItem)

        loginItem.target = self
        loginItem.action = #selector(toggleOpenAtLogin(_:))
        menu.addItem(loginItem)

        menu.addItem(.separator())
        quitItem.target = self
        quitItem.action = #selector(quit(_:))
        quitItem.keyEquivalentModifierMask = [.command]
        menu.addItem(quitItem)

        updateSystemItems()
        render()
    }

    /// Native section header on macOS 14+ (VoiceOver announces it as a
    /// heading); a small, semibold, secondary-coloured disabled item on 13.
    private static func sectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) {
            return NSMenuItem.sectionHeader(title: title)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        return item
    }

    // MARK: NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        updateSystemItems()
        store.refreshOnOpen()
        render()
        startTicking()
    }

    func menuDidClose(_ menu: NSMenu) {
        stopTicking()
    }

    private func startTicking() {
        stopTicking()
        let timer = Timer(timeInterval: Self.tickInterval, target: self,
                          selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = 1
        // `.common` includes the event-tracking mode an open menu runs in;
        // a default-mode timer would never fire while the menu is visible.
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTicking() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    @objc private func tick() {
        store.refreshIfDue()
        render()
    }

    // MARK: Rendering

    /// Rebuilds every dynamic row from the store. Cheap and idempotent:
    /// items whose content is unchanged aren't touched.
    private func render() {
        let now = Date()
        apply(MenuPresenter.headerRow(store: store, now: now), to: headerItem)
        replaceRows(&deviceItems, after: devicesHeader,
                    with: MenuPresenter.deviceRows(store.devices, now: now))
        replaceRows(&codexItems, after: codexHeader,
                    with: MenuPresenter.codexRows(store.codex, now: now))

        refreshItem.title = store.isRefreshing ? Copy.refreshing : Copy.refresh
        refreshItem.isEnabled = !store.isRefreshing
    }

    /// Updates rows in place when the count is unchanged (the usual case), so
    /// an open menu doesn't jump or lose the keyboard highlight on every
    /// refresh. Only a change in the number of rows rebuilds the section.
    private func replaceRows(_ items: inout [NSMenuItem], after anchor: NSMenuItem, with rows: [StatusRow]) {
        if items.count == rows.count {
            for (item, row) in zip(items, rows) { apply(row, to: item) }
            return
        }
        for item in items { menu.removeItem(item) }
        var index = menu.index(of: anchor) + 1
        items = rows.map { row in
            let item = NSMenuItem()
            apply(row, to: item)
            menu.insertItem(item, at: index)
            index += 1
            return item
        }
    }

    /// Keep status rows read-only without drawing them as disabled text. — GPT-6.2 Sol
    private func apply(_ row: StatusRow, to item: NSMenuItem) {
        if let current = item.representedObject as? StatusRow, current == row { return }
        item.representedObject = row
        item.isEnabled = false
        item.title = [row.title, row.detail].compactMap { $0 }.joined(separator: ", ")

        let width: CGFloat = 320
        let textX: CGFloat = 36
        let textWidth = width - textX - 14
        let padding: CGFloat = 5
        let titleHeight: CGFloat = 17
        var detailHeight: CGFloat = 0
        let view = NSView()

        if let detail = row.detail {
            let label = NSTextField(wrappingLabelWithString: detail)
            label.font = .menuFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.maximumNumberOfLines = 2
            label.preferredMaxLayoutWidth = textWidth
            detailHeight = min(30, ceil(label.intrinsicContentSize.height))
            label.frame = NSRect(x: textX, y: padding, width: textWidth, height: detailHeight)
            view.addSubview(label)
        }

        let titleY = padding + detailHeight
        let title = NSTextField(labelWithString: row.title)
        title.font = .menuFont(ofSize: 0)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: textX, y: titleY, width: textWidth, height: titleHeight)
        view.addSubview(title)

        if let symbol = Self.symbolImage(row) {
            let image = NSImageView(image: symbol)
            image.frame = NSRect(x: 14, y: titleY, width: 16, height: titleHeight)
            view.addSubview(image)
        }

        view.frame = NSRect(x: 0, y: 0, width: width, height: titleY + titleHeight + padding)
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.staticText)
        view.setAccessibilityLabel(item.title)
        item.view = view
    }

    /// Coloured SF Symbol for a row. Not a template image, so the menu keeps
    /// the colour; system colours adapt to light/dark appearance on their own.
    private static func symbolImage(_ row: StatusRow) -> NSImage? {
        guard let base = NSImage(systemSymbolName: row.symbol, accessibilityDescription: row.symbolLabel) else {
            return nil
        }
        let color: NSColor
        switch row.tone {
        case .good: color = .systemGreen
        case .bad: color = .systemRed
        case .warning: color = .systemOrange
        case .neutral: color = .labelColor
        case .muted: color = .secondaryLabelColor
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let image = base.withSymbolConfiguration(configuration) ?? base
        image.isTemplate = false
        // Re-stated on the configured copy so VoiceOver always gets the
        // state name for the icon, not just its shape.
        image.accessibilityDescription = row.symbolLabel
        return image
    }

    /// Items backed by system state rather than the store. Refreshed each
    /// time the menu opens (cheap local checks; no subprocess).
    private func updateSystemItems() {
        logsItem.isEnabled = BridgePaths.logsAvailable

        switch LoginItem.state {
        case .unavailable:
            loginItem.title = Copy.openAtLogin
            loginItem.state = .off
            loginItem.isEnabled = false
        case .off:
            loginItem.title = Copy.openAtLogin
            loginItem.state = .off
            loginItem.isEnabled = true
        case .on:
            loginItem.title = Copy.openAtLogin
            loginItem.state = .on
            loginItem.isEnabled = true
        case .needsApproval:
            loginItem.title = Copy.openAtLoginNeedsApproval
            loginItem.state = .mixed
            loginItem.isEnabled = true
        }
    }

    // MARK: Actions

    @objc private func openDashboardFromMenu(_ sender: Any?) {
        openDashboard()
    }

    @objc private func refreshNow(_ sender: Any?) {
        store.refreshNow()
    }

    @objc private func showLogs(_ sender: Any?) {
        BridgePaths.revealLogsInFinder()
    }

    /// Off → register; On → unregister; Needs approval → open the Login Items
    /// pane, which is the only place the user can approve it.
    @objc private func toggleOpenAtLogin(_ sender: Any?) {
        let current = LoginItem.state
        guard current != .unavailable else { return }
        if current == .needsApproval {
            LoginItem.openSystemSettings()
            return
        }
        do {
            try LoginItem.setEnabled(current == .off)
            // Registering can succeed yet still need the user's OK in System
            // Settings; take them straight there since they just asked for it.
            if LoginItem.state == .needsApproval {
                LoginItem.openSystemSettings()
            }
        } catch {
            presentLoginItemError()
        }
        updateSystemItems()
    }

    private func presentLoginItemError() {
        // An agent (LSUIElement) app must activate itself for the alert to
        // appear in front of other apps.
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Copy.loginItemErrorTitle
        alert.informativeText = Copy.loginItemErrorBody
        alert.addButton(withTitle: Copy.openLoginItemsSettings)
        alert.addButton(withTitle: Copy.ok)
        if alert.runModal() == .alertFirstButtonReturn {
            LoginItem.openSystemSettings()
        }
    }

    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(nil)
    }
}

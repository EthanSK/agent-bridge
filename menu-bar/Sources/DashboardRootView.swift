//
//  DashboardRootView.swift
//  Agent Bridge menu-bar app
//
//  The dashboard window's content: a sidebar of pages and the selected page.
//
//    Overview            live summary + what needs attention + recent activity
//    Bridge
//      Devices           paired Macs: live reachability and their log history
//      Messages          sent/received steps recorded in this Mac's log
//      Remote Commands   `run` / bridge_run_command history and recorded results
//      Codex Inbox       live Codex receiver, tasks, queues and recent deliveries
//    This Mac
//      Diagnostics       versions, check sources, receivers, log coverage
//      Features          everything Agent Bridge does, and where to find it
//
//  The selected page lives in DashboardStore so the main menu (⌘1…⌘7) and
//  the menu-bar menu can switch pages too.
//

import SwiftUI

struct DashboardRootView: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        NavigationSplitView {
            DashboardSidebar(store: store)
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            DashboardDetail(store: store)
        }
        .frame(minWidth: 760, minHeight: 480)
    }
}

// MARK: - Sidebar

struct DashboardSidebar: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        List {
            row(.overview, count: problemCount)
            Section(DashCopy.sidebarBridge) {
                row(.devices, count: unreachableCount)
                row(.messages)
                row(.commands)
                row(.codex, count: codexWaiting)
            }
            Section(DashCopy.sidebarThisMac) {
                row(.diagnostics)
                row(.features)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            footer
        }
    }

    private func row(_ section: DashboardSection, count: Int = 0) -> some View {
        let selected = (store.selection ?? .overview) == section
        // An explicit action owns mouse and accessibility navigation. The
        // previous split-view sidebar relied on implicit List selection,
        // which could show a page without making its sidebar rows actionable.
        return Button { store.show(section) } label: {
            HStack {
                Label(DashCopy.title(section), systemImage: DashCopy.symbol(section))
                Spacer(minLength: 8)
                if count > 0 { Text("\(count)").foregroundStyle(.secondary) }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(DashCopy.title(section))
        .accessibilityValue(count > 0 ? "\(count)" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowBackground(selected ? Color.accentColor.opacity(0.18) : Color.clear)
    }

    // Badges are counts from the LIVE checks only (0 hides the badge).

    private var problemCount: Int {
        DashboardPresenter.attention(
            devices: store.status.devices, codex: store.status.codex,
            details: store.status.codexDetails, history: store.history, now: store.now
        ).filter { $0.severity == .problem }.count
    }

    private var unreachableCount: Int {
        store.status.devices.value?.pairedDevices.filter { $0.reachability == .unreachable }.count ?? 0
    }

    private var codexWaiting: Int {
        store.status.codex.value?.totalWaiting ?? 0
    }

    /// App name + the version of the running bundle (same source as the
    /// menu's first row).
    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(AppIdentity.name())
                .font(.callout.weight(.semibold))
            if let version = AppIdentity.versionDescription() {
                Text(version)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Detail

struct DashboardDetail: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        Group {
            switch store.selection ?? .overview {
            case .overview: OverviewPage(store: store)
            case .devices: DevicesPage(store: store)
            case .messages: MessagesPage(store: store)
            case .commands: CommandsPage(store: store)
            case .codex: CodexPage(store: store)
            case .diagnostics: DiagnosticsPage(store: store)
            case .features: FeaturesPage(store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Shared store-derived text

extension DashboardStore {
    /// "Checked 20 seconds ago" / "Checking…" for the live probes (same rules
    /// as the menu's header row).
    var liveFreshness: String {
        let now = self.now
        if status.isRefreshing {
            if let last = status.lastCycleFinishedAt {
                return Copy.checkingSince(MenuPresenter.relative(last, now: now))
            }
            return Copy.checking
        }
        if let last = status.lastCycleFinishedAt {
            return Copy.checked(MenuPresenter.relative(last, now: now))
        }
        return Copy.notCheckedYet
    }

    /// "Log read 10 seconds ago · covers 3 Dec 09:12 – now", or why there is
    /// no history.
    var historyFreshness: String {
        guard let history else {
            return historyLoading ? DashCopy.readingLog : DashCopy.logNotReadYet
        }
        guard history.coverage.fileExists else { return DashCopy.noLogYet }
        return DashCopy.logRead(MenuPresenter.relative(history.readAt, now: now))
    }
}

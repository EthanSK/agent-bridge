//
//  DashboardDevicesPage.swift
//  Agent Bridge menu-bar app
//
//  Devices: every paired Mac, with two clearly separate kinds of fact.
//
//    Live check          → from the latest `agent-bridge status --json` probe
//                          (the same one the menu uses): reachable or not,
//                          which network path answered, round-trip time.
//    From this Mac's log → what this Mac recorded about that device: messages
//                          written to its inbox, failures, messages received
//                          from it, remote commands, notifications, the last
//                          time someone ran a check by hand.
//
//  Devices that appear only in the log (e.g. since unpaired) are listed after
//  the paired ones and say so, rather than being hidden or shown as offline.
//
//  Nothing here contacts a device: no "ping", no "run", no "connect". The
//  only command offered is a copyable read-only `agent-bridge status <name>`.
//

import SwiftUI

/// One row of the devices table: a live probe entry and/or log history.
struct DeviceRowModel: Identifiable, Equatable {
    /// Lowercased name: the log matches names case-insensitively.
    var id: String { isLocal ? "local" : name.lowercased() }
    let name: String
    var displayName: String { isLocal && name == "local" ? Copy.thisDevice : DeviceLabels.current.displayName(for: name) }
    let live: DeviceSnapshot.Device?
    let history: DeviceHistory
    var routes: [DeviceSnapshot.Device] = []
    var retiredRoutes: [String] = []
    var isLocal = false
    var missingFromCompleteSnapshot = false

    func matches(_ candidate: String) -> Bool {
        candidate.caseInsensitiveCompare(name) == .orderedSame || candidate.lowercased() == id
            || routes.contains { candidate.caseInsensitiveCompare($0.name) == .orderedSame }
            || retiredRoutes.contains { candidate.caseInsensitiveCompare($0) == .orderedSame }
    }

    /// Paired devices in probe order, then log-only devices by name.
    static func rows(snapshot: DeviceSnapshot?, history: ActivityHistory?,
                     groups: [String: Any] = PairedDevice.configured) -> [DeviceRowModel] {
        let localName = snapshot?.localName ?? "local"
        var rows = [DeviceRowModel(name: localName, live: nil, history: DeviceHistory(), isLocal: true)]
        let localNames: Set<String> = ["local", "self", "localhost", localName.lowercased()]
        var seen = localNames.union((snapshot?.devices ?? []).map { $0.name.lowercased() })
        let pairedDevices = PairedDevice.group(snapshot?.devices ?? [], groups: groups)
        for device in pairedDevices where !localNames.contains(device.name.lowercased()) {
            var retiredRoutes: [String] = []
            // A previously verified route can remain in the log after unpairing.
            // Do not infer removal from a snapshot that omitted some live routes.
            if snapshot?.hiddenDeviceCount == 0,
               let group = groups.keys.sorted().first(where: { $0.caseInsensitiveCompare(device.name) == .orderedSame }),
               let aliases = groups[group] as? [String] {
                for alias in aliases {
                    let key = alias.lowercased()
                    guard history?.devices[key] != nil, seen.insert(key).inserted else { continue }
                    retiredRoutes.append(alias)
                }
            }
            rows.append(.init(name: device.name, live: device.preferredRoute,
                              history: history?.device(named: device.name) ?? DeviceHistory(),
                              routes: device.routes, retiredRoutes: retiredRoutes))
        }
        var logOnly: [DeviceRowModel] = []
        for (key, deviceHistory) in history?.devices ?? [:] where !seen.contains(key) {
            logOnly.append(DeviceRowModel(name: deviceHistory.displayName ?? key, live: nil, history: deviceHistory,
                                          missingFromCompleteSnapshot: snapshot?.hiddenDeviceCount == 0))
        }
        logOnly.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return rows + logOnly
    }
}

struct DevicesPage: View {
    @ObservedObject var store: DashboardStore

    var body: some View {
        VStack(spacing: 0) {
            DashboardPageHeader(title: DashCopy.title(.devices), subtitle: subtitle, store: store)
            Divider()
            content
        }
    }

    private var subtitle: String {
        let probe = store.status.devices
        let freshness = probe.failure.map { failure in
            probe.value == nil ? store.liveFreshness : DashCopy.lastKnownBecause(Copy.failureReason(failure))
        } ?? store.liveFreshness
        guard let omitted = probe.value?.hiddenDeviceCount, omitted > 0 else { return freshness }
        return freshness + " · " + Copy.moreRoutes(omitted)
    }

    private var rows: [DeviceRowModel] {
        DeviceRowModel.rows(snapshot: store.status.devices.value, history: store.history)
    }

    @ViewBuilder
    private var content: some View {
        let rows = self.rows
        let probe = store.status.devices
        if probe.value == nil, let failure = probe.failure {
            Text(Copy.failureReason(failure)).foregroundStyle(.secondary).padding(8)
        } else if let snapshot = probe.value, snapshot.devices.isEmpty && rows.count == 1 {
            HStack {
                Text(Copy.noDevices).foregroundStyle(.secondary)
                CommandChip(command: "agent-bridge setup")
            }
            .padding(8)
        }
        VSplitView {
            table(rows).frame(minHeight: 150, idealHeight: 260)
            inspector(rows).frame(minHeight: 180, idealHeight: 300)
        }
    }

    // MARK: Table

    private func table(_ rows: [DeviceRowModel]) -> some View {
        Table(rows, selection: selection(rows)) {
            TableColumn(DashCopy.columnStatus) { row in
                liveStatus(row)
            }
            .width(min: 120, ideal: 150)
            TableColumn(DashCopy.columnDevice) { row in
                Text(row.displayName)
            }
            .width(min: 120, ideal: 180)
            TableColumn(DashCopy.columnConnection) { row in
                Text(connection(row) ?? "")
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 110)
            TableColumn(DashCopy.columnLastMessage) { row in
                Text(lastMessage(row).map { MenuPresenter.relative($0, now: store.now) } ?? DashCopy.notRecorded)
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 140)
            TableColumn(DashCopy.columnLastCommand) { row in
                Text(histories(row).compactMap(\.lastCommandAt).max().map { MenuPresenter.relative($0, now: store.now) } ?? DashCopy.notRecorded)
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 140)
        }
        .accessibilityLabel(DashCopy.title(.devices))
    }

    /// The table selects a device; the inspector can retain a specific route.
    private func selection(_ rows: [DeviceRowModel]) -> Binding<String?> {
        Binding(
            get: { store.selectedDevice.flatMap { selected in rows.first { $0.matches(selected) }?.id } },
            set: { key in
                guard key != store.selectedDevice.flatMap({ selected in rows.first { $0.matches(selected) }?.id }) else { return }
                let row = key.flatMap { key in rows.first { $0.id == key } }
                store.selectedDevice = row?.live?.name ?? row?.id
            }
        )
    }

    private func isStale() -> Bool {
        let probe = store.status.devices
        if probe.failure != nil { return true }
        guard let at = probe.valueAt else { return true }
        return store.now.timeIntervalSince(at) > StatusStore.staleAfter
    }

    /// Live state words + symbol. Grey and "Last known" when not current;
    /// Log-only rows require a complete, current check before claiming they are unpaired.
    private func liveStatus(_ row: DeviceRowModel, route: DeviceSnapshot.Device? = nil) -> some View {
        if row.isLocal { return StatusLabel(Copy.thisDevice, symbol: "desktopcomputer", tone: .neutral) }
        guard let device = route ?? row.live else {
            return StatusLabel(missingStatus(confirmed: row.missingFromCompleteSnapshot),
                               symbol: "clock.arrow.circlepath", tone: .muted)
        }
        let label = DashboardPresenter.reachability(device.reachability)
        if isStale() {
            return StatusLabel(Copy.lastKnown(label.step), symbol: label.symbol, tone: .muted)
        }
        return StatusLabel(label)
    }

    private func missingStatus(confirmed: Bool) -> String {
        if confirmed && !isStale() { return DashCopy.notInPairedList }
        return store.status.devices.inFlight ? Copy.checkingDevices : Copy.unknownStatus
    }

    private func connection(_ row: DeviceRowModel, route: DeviceSnapshot.Device? = nil) -> String? {
        if route == nil && row.routes.count > 1 { return Copy.routeCount(row.routes.count) }
        switch (route ?? row.live)?.transport {
        case .localNetwork?: return Copy.localNetwork
        case .internet?: return Copy.internet
        case nil: return nil
        }
    }

    private func lastMessage(_ row: DeviceRowModel) -> Date? {
        histories(row).flatMap { [$0.lastWrittenAt, $0.lastReceivedAt] }.compactMap { $0 }.max()
    }

    private func histories(_ row: DeviceRowModel) -> [DeviceHistory] {
        guard !row.routes.isEmpty, let history = store.history else { return [row.history] }
        return (row.routes.map(\.name) + row.retiredRoutes).map { history.device(named: $0) }
    }

    // MARK: Inspector

    @ViewBuilder
    private func inspector(_ rows: [DeviceRowModel]) -> some View {
        if let key = store.selectedDevice, let row = rows.first(where: { $0.matches(key) }) {
            let retiredRoute = row.retiredRoutes.first { $0.caseInsensitiveCompare(key) == .orderedSame }
            let route = retiredRoute == nil
                ? row.routes.first { $0.name.caseInsensitiveCompare(key) == .orderedSame } ?? row.live
                : nil
            let routeName = retiredRoute ?? route?.name ?? row.name
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(row.displayName)
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if row.isLocal {
                            Button(DashCopy.title(.codex)) { store.show(.codex) }
                            Button(DashCopy.title(.diagnostics)) { store.show(.diagnostics) }
                        } else {
                            Button(DashCopy.showMessages) { store.show(.messages, forDevice: routeName) }
                            Button(DashCopy.showCommands) { store.show(.commands, forDevice: routeName) }
                        }
                    }
                    if row.isLocal {
                        DashboardBox(title: Copy.thisDevice) { Text(DashCopy.thisDeviceDetail) }
                    } else {
                        if row.routes.count + row.retiredRoutes.count > 1 {
                            Picker(DashCopy.connectionRoute, selection: Binding(get: { routeName }, set: { store.selectedDevice = $0 })) {
                                ForEach(row.routes, id: \.name) { member in
                                    let state = DashboardPresenter.reachability(member.reachability).step
                                    Text("\(member.name) · \(connection(row, route: member) ?? DashCopy.notReported) · \(isStale() ? Copy.lastKnown(state) : state)")
                                        .tag(member.name)
                                }
                                ForEach(row.retiredRoutes, id: \.self) { name in
                                    Text("\(name) · \(missingStatus(confirmed: true))").tag(name)
                                }
                            }
                        }
                        HStack(alignment: .top, spacing: 12) {
                            liveBox(row, route: route, isRetiredRoute: retiredRoute != nil)
                            historyBox(store.history?.device(named: routeName) ?? row.history)
                        }
                        if route != nil {
                            HStack(spacing: 8) {
                                Text(DashCopy.checkFromTerminal).font(.callout).foregroundStyle(.secondary)
                                CommandChip(command: "agent-bridge status " + ShellQuote.argument(routeName))
                            }
                        }
                    }
                }
                .padding(16)
            }
        } else {
            EmptyStateView(symbol: "desktopcomputer", title: DashCopy.selectDevice,
                           detail: DashCopy.selectDeviceDetail)
        }
    }

    private func liveBox(_ row: DeviceRowModel, route: DeviceSnapshot.Device?, isRetiredRoute: Bool) -> some View {
        DashboardBox(title: DashCopy.liveCheckTitle, source: .live) {
            if let device = route {
                liveStatus(row, route: device)
                FactRow(DashCopy.connection, connection(row, route: device) ?? DashCopy.notReported, muted: connection(row, route: device) == nil)
                FactRow(DashCopy.roundTrip,
                        device.reachability == .reachable ? (device.latencyMs.map(Copy.latency) ?? DashCopy.notReported) : DashCopy.notApplicable,
                        muted: device.reachability != .reachable || device.latencyMs == nil)
                FactRow(DashCopy.checked,
                        store.status.devices.valueAt.map { MenuPresenter.relative($0, now: store.now) } ?? Copy.notCheckedYet)
            } else {
                let confirmed = isRetiredRoute || row.missingFromCompleteSnapshot
                let detail = confirmed && !isStale()
                    ? (isRetiredRoute ? DashCopy.retiredRouteDetail : DashCopy.notInPairedListDetail)
                    : missingStatus(confirmed: confirmed)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func historyBox(_ history: DeviceHistory) -> some View {
        return DashboardBox(title: DashCopy.historyTitle, source: .log) {
            if store.history == nil || store.history?.coverage.fileExists == false {
                Text(store.historyFreshness)
                    .foregroundStyle(.secondary)
            } else {
                FactRow(DashCopy.writtenToItsInbox, countAndWhen(history.written, history.lastWrittenAt))
                FactRow(DashCopy.sendFailures, countAndWhen(history.sendFailures, history.lastSendFailureAt),
                        muted: history.sendFailures == 0)
                FactRow(DashCopy.receivedFromIt, countAndWhen(history.received, history.lastReceivedAt))
                FactRow(DashCopy.remoteCommands, countAndWhen(history.commands, history.lastCommandAt))
                FactRow(DashCopy.notificationsShown, countAndWhen(history.notifications, history.lastNotificationAt))
                FactRow(DashCopy.lastManualCheck, manualCheck(history.lastCheck), muted: history.lastCheck == nil)
                FactRow(DashCopy.lastLearningsSync,
                        history.lastLearningsSyncAt.map { MenuPresenter.relative($0, now: store.now) } ?? DashCopy.notRecorded,
                        muted: history.lastLearningsSyncAt == nil)
                FactRow(DashCopy.lastPathUsed, history.lastRoute.map(DashCopy.routeName) ?? DashCopy.notRecorded,
                        muted: history.lastRoute == nil)
                Text(DashCopy.historyWindowNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "3 · last 2 hours ago", or "None recorded".
    private func countAndWhen(_ count: Int, _ date: Date?) -> String {
        guard count > 0 else { return DashCopy.noneRecorded }
        guard let date else { return "\(count)" }
        return DashCopy.countLast(count, MenuPresenter.relative(date, now: store.now))
    }

    private func manualCheck(_ check: DeviceHistory.RecordedCheck?) -> String {
        guard let check else { return DashCopy.notRecorded }
        let when = MenuPresenter.relative(check.date, now: store.now)
        switch check.result {
        case .reachable(let latency):
            return DashCopy.checkResult(latency.map { Copy.reachable + " · " + Copy.latency($0) } ?? Copy.reachable, when)
        case .unreachable:
            return DashCopy.checkResult(Copy.unreachable, when)
        case .failed(let code):
            return DashCopy.checkResult(code.map { Copy.probeError + " · " + DashCopy.exitCode($0) } ?? Copy.probeError, when)
        }
    }
}

import Foundation

/// A device and its configured routes. Explicit groups are for routes whose
/// physical identity was verified. Names, user names and SSH keys can be
/// shared by unrelated machines and are never used to infer a group.
struct PairedDevice: Equatable {
    let name: String
    let routes: [DeviceSnapshot.Device]

    var preferredRoute: DeviceSnapshot.Device? {
        routes.first { $0.reachability == .reachable }
            ?? routes.first { $0.reachability == .error }
            ?? routes.first { $0.reachability == .unknown }
            ?? routes.first
    }
    var reachability: DeviceSnapshot.Device.Reachability { preferredRoute?.reachability ?? .unknown }

    private static let configured = (UserDefaults.standard.dictionary(forKey: "DeviceRouteGroups") ?? [:])

    static func group(_ routes: [DeviceSnapshot.Device], groups: [String: Any] = configured) -> [Self] {
        var names: [String: String] = [:]
        for route in routes { names[route.name.lowercased()] = route.name }

        var primaryByRoute: [String: String] = [:]
        for primary in groups.keys.sorted() {
            let primaryKey = primary.lowercased()
            guard names[primaryKey] != nil, primaryByRoute[primaryKey] == nil,
                  let aliases = groups[primary] as? [String] else { continue }
            primaryByRoute[primaryKey] = primaryKey
            for alias in aliases {
                let key = alias.lowercased()
                guard names[key] != nil, primaryByRoute[key] == nil else { continue }
                primaryByRoute[key] = primaryKey
            }
        }

        var keys: [String] = []
        var routesByKey: [String: [DeviceSnapshot.Device]] = [:]
        for route in routes {
            let key = route.name.lowercased()
            let groupKey = primaryByRoute[key] ?? key
            if routesByKey[groupKey] == nil { keys.append(groupKey) }
            routesByKey[groupKey, default: []].append(route)
        }
        return keys.compactMap { key in
            guard let name = names[key], let members = routesByKey[key] else { return nil }
            // The primary route wins if more than one route has the same usable status.
            let ordered = members.filter { $0.name == name } + members.filter { $0.name != name }
            return PairedDevice(name: name, routes: ordered)
        }
    }
}

extension DeviceSnapshot {
    var pairedDevices: [PairedDevice] { PairedDevice.group(devices) }
}

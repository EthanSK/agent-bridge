import Foundation

/// Optional names for display in the app. Keys remain the bridge names used
/// by pairing, status requests, activity lookup and copied terminal commands.
struct DeviceLabels {
    static let current = DeviceLabels(UserDefaults.standard.dictionary(forKey: "DeviceDisplayNames") ?? [:])

    private let names: [String: String]

    init(_ preferences: [String: Any]) {
        var names: [String: String] = [:]
        for key in preferences.keys.sorted() {
            if let label = DisplayText.clean(preferences[key] as? String) {
                names[key.lowercased()] = label
            }
        }
        self.names = names
    }

    func displayName(for bridgeName: String) -> String {
        names[bridgeName.lowercased()] ?? bridgeName
    }
}

// Connects the released Agent Bridge app to its signed Sparkle update feed.
// Source-only developer builds can still compile without the framework.
import AppKit
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
enum AppUpdater {
    static var isAvailable: Bool {
        #if canImport(Sparkle)
        return true
        #else
        return false
        #endif
    }

    #if canImport(Sparkle)
    private static let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    static func start() {
        #if canImport(Sparkle)
        _ = controller
        #endif
    }

    static func check(_ sender: Any?) {
        #if canImport(Sparkle)
        controller.checkForUpdates(sender)
        #endif
    }
}

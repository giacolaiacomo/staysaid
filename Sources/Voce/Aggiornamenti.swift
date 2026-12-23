import AppKit
import Sparkle

/// Staysaid's updates: Sparkle reads the list of versions from the latest GitHub release,
/// downloads the new one, checks its signature and installs it. Outside the bundle (in development) it does nothing.
@MainActor
enum Aggiornamenti {
    private static let controllore: SPUStandardUpdaterController? = {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }()

    /// Call at launch: from here on Sparkle checks on its own, once a day.
    static func avvia() { _ = controllore }

    static var disponibili: Bool { controllore != nil }

    /// The check requested by hand: it always shows an answer, even «you're up to date».
    static func controlla() {
        NSApp.activate(ignoringOtherApps: true)
        controllore?.checkForUpdates(nil)
    }
}

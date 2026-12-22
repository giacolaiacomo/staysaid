import AppKit
import Sparkle

/// Gli aggiornamenti di Staysaid: Sparkle legge l'elenco delle versioni dall'ultimo rilascio su GitHub,
/// scarica quella nuova, ne controlla la firma e la installa. Fuori dal pacchetto (in sviluppo) non fa niente.
@MainActor
enum Aggiornamenti {
    private static let controllore: SPUStandardUpdaterController? = {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }()

    /// Da chiamare all'avvio: da qui Sparkle controlla da solo, una volta al giorno.
    static func avvia() { _ = controllore }

    static var disponibili: Bool { controllore != nil }

    /// Il controllo chiesto a mano: mostra sempre una risposta, anche «sei aggiornato».
    static func controlla() {
        NSApp.activate(ignoringOtherApps: true)
        controllore?.checkForUpdates(nil)
    }
}

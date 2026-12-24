import Foundation
import Observation
import VoceCore

/// What the meeting reader shows under the audio bar.
enum ModoLettore: Hashable { case testo, recap }

/// Who writes the recap, as chosen in Settings.
enum AutoreScelto: String { case mac, assistente }

/// What the recap tab can offer for a meeting that has no recap yet.
enum ProntoRecap: Equatable {
    /// The model is on this Mac: the tab offers «Riassumi».
    case mac
    /// The model was chosen but isn't downloaded.
    case senzaModello
    /// This build has no engine inside.
    case senzaMotore
    /// The person asks a connected assistant: nothing runs here.
    case assistente
}

/// What the views need from the app to show and ask for recaps. Shared through the SwiftUI environment.
@MainActor @Observable
final class PorteRecap {
    let coordinatore: CoordinatoreRecap
    /// What the recap tab can offer right now: it follows the Settings and the models on disk.
    @ObservationIgnored var pronto: () -> ProntoRecap = { .senzaModello }
    /// Brings the window to Settings › Recap.
    @ObservationIgnored var apriImpostazioni: () -> Void = {}

    init(coordinatore: CoordinatoreRecap) { self.coordinatore = coordinatore }
}

extension TitoliRecap {
    /// The titles in the language of the app.
    static var locali: TitoliRecap {
        TitoliRecap(recap: "Recap".loc, decisioni: "Decisioni".loc, compiti: "Cose da fare".loc, domande: "Domande aperte".loc, punti: "Punti chiave".loc,
                    daControllare: "da controllare".loc)
    }
}

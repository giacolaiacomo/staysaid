import Foundation
import Observation
import VoceCore

/// The download of one recap model, started and stopped from Settings. Nothing starts by itself.
@MainActor @Observable
final class ScaricoRecap {
    enum Stato: Equatable {
        case assente
        /// From 0 to 1.
        case inCorso(Double)
        case pronto
        /// The sentence to show.
        case errore(String)
    }

    let modello: ModelloLocaleRecap
    private(set) var stato: Stato

    init(modello: ModelloLocaleRecap) {
        self.modello = modello
        stato = modello.file.presente ? .pronto : .assente
    }

    /// Starts or resumes the download.
    func scarica() {}

    /// Stops the download; what is on disk stays, to resume from there.
    func ferma() {}

    /// Stops and removes the model from disk.
    func cancella() {}
}

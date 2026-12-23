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
    @ObservationIgnored private var lavoro: Task<Void, Never>?
    /// Which download may still write `stato`: a removed one has nothing left to say.
    @ObservationIgnored private var giro = 0

    init(modello: ModelloLocaleRecap) {
        self.modello = modello
        stato = modello.file.presente ? .pronto : .assente
    }

    /// Starts or resumes the download.
    func scarica() {
        // The previews never download.
        guard Anteprime.richieste == nil else { return }
        switch stato {
        case .assente, .errore: break
        case .inCorso, .pronto: return
        }
        let file = modello.file
        stato = .inCorso(frazione(ScaricaModelli.dimensione(file.parziale)))
        giro += 1
        let mio = giro
        let precedente = lavoro
        lavoro = Task {
            // A removed download may still be checking its file: two at once would share the partial one.
            await precedente?.value
            do {
                try Task.checkCancellation()
                try await ScaricaModelli.scarica(file) { byte in
                    Task { @MainActor [weak self] in self?.avanza(byte, giro: mio) }
                }
                chiudi(.pronto, giro: mio)
            } catch where error is CancellationError || Task.isCancelled {
                // Stopped on purpose: also when the download answers «interrotto» instead of the cancellation.
                chiudi(.assente, giro: mio)
            } catch {
                chiudi(.errore(messaggio(error)), giro: mio)
            }
        }
    }

    /// Stops the download; what is on disk stays, to resume from there.
    func ferma() {
        lavoro?.cancel()
    }

    /// Stops and removes the model from disk.
    func cancella() {
        ferma()
        giro += 1
        // The partial file first: a download finishing right now can then no longer move it into place.
        try? FileManager.default.removeItem(at: modello.file.parziale)
        try? FileManager.default.removeItem(at: modello.file.destinazione)
        stato = .assente
    }

    private func frazione(_ byte: Int64) -> Double {
        modello.file.byte > 0 ? min(1, Double(byte) / Double(modello.file.byte)) : 0
    }

    /// Progress never goes back, and a late report doesn't reopen a finished download.
    private func avanza(_ byte: Int64, giro mio: Int) {
        guard mio == giro, case .inCorso(let prima) = stato else { return }
        stato = .inCorso(max(prima, frazione(byte)))
    }

    private func chiudi(_ esito: Stato, giro mio: Int) {
        guard mio == giro else { return }
        stato = esito
    }

    private func messaggio(_ errore: any Error) -> String {
        switch errore as? ErroreScaricamento {
        case .spazio?:
            "Non c'è abbastanza spazio sul disco: servono circa %@ liberi."
                .loc(ByteCountFormatter.string(fromByteCount: modello.file.byte, countStyle: .file))
        case .contenutoDiverso?: "Il file scaricato non è quello giusto. Riprova: riparte da capo.".loc
        case .risposta(let codice)?: "Il server ha risposto con un errore (%@). Riprova tra poco.".loc(String(codice))
        default: "La connessione si è interrotta. Riprova: riparte da dove era arrivato.".loc
        }
    }
}

import Foundation
import TranscribeCpp
import VoceCore

// Usage: staysaid-engine <modello.gguf> [modello-parlanti.gguf]. Reads requests from stdin, one JSON line each, and answers on stdout.
guard CommandLine.arguments.count == 2 || CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("uso: staysaid-engine <modello.gguf> [modello-parlanti.gguf]\n".utf8)); exit(64)
}

enum Misure {
    static let frequenza = LettoreWAV.frequenza
    /// A block of words lasts ten minutes at most.
    static let bloccoMax = 10 * 60 * frequenza
    /// The cut is searched in the last thirty seconds of the block.
    static let codaTaglio = 30 * frequenza
    /// Speaker detection gets the audio in thirty-second chunks.
    static let passoTurni = 30 * frequenza
}

/// Words with timings, in seconds from the start of the file. In blocks, so memory doesn't grow with duration.
func parole(_ sessione: Session, _ lettore: LettoreWAV) throws -> [Parola] {
    var risultato: [Parola] = []
    let totale = lettore.campioni
    var inizio = 0
    while inizio < totale {
        var fine = totale
        if totale - inizio > Misure.bloccoMax {
            let daCoda = inizio + Misure.bloccoMax - Misure.codaTaglio
            let coda = try lettore.leggi(da: daCoda, quanti: Misure.codaTaglio)
            fine = daCoda + TaglioBlocchi.punto(in: coda)
        }
        if fine <= inizio { fine = min(totale, inizio + Misure.bloccoMax) }
        let spostamento = Double(inizio) / Double(Misure.frequenza)
        let blocco = try lettore.leggi(da: inizio, quanti: fine - inizio)
        // A block of exact zeros has nothing to transcribe.
        if !blocco.allSatisfy({ $0 == 0 }) {
            let trascrizione = try sessione.run(blocco, options: RunOptions(timestamps: .word, transcriptStyle: .verbatim, language: nil))
            for w in trascrizione.words {
                let testo = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if testo.isEmpty { continue }
                let da = Double(w.t0Ms) / 1000 + spostamento
                risultato.append(Parola(inizio: da, fine: max(da, Double(w.t1Ms) / 1000 + spostamento), testo: testo))
            }
        }
        inizio = fine
    }
    return risultato
}

/// Who speaks when. The model numbers from 1, we from 0.
func turni(_ sessione: DiarizeSession, _ lettore: LettoreWAV) throws -> [Turno] {
    guard lettore.campioni > 0 else { return [] }
    let flusso = try sessione.stream()
    var da = 0
    while da < lettore.campioni {
        let pezzo = try lettore.leggi(da: da, quanti: Misure.passoTurni)
        if pezzo.isEmpty { break }
        _ = try flusso.feed(pezzo)
        da += pezzo.count
    }
    return try flusso.flush().segments
        .filter { $0.t1Ms > $0.t0Ms }
        .map { Turno(inizio: Double($0.t0Ms) / 1000, fine: Double($0.t1Ms) / 1000, persona: max(0, Int($0.speakerId) - 1)) }
        .sorted { $0.inizio < $1.inizio }
}

// In a function: models and sessions must be freed before exit, otherwise Metal aborts.
func servi(_ percorso: String, _ percorsoParlanti: String?) throws {
    let modello = try Model(path: percorso)
    let sessione = try modello.session()
    // The speaker model is loaded at the first request for turns.
    var parlanti: (modello: Model, sessione: DiarizeSession)?
    defer { parlanti = nil }

    while let riga = readLine() {
        guard let r = try? JSONDecoder().decode(Richiesta.self, from: Data(riga.utf8)) else { continue }
        let inizio = ContinuousClock.now
        var testo: String?
        var paroleTrovate: [Parola]?
        var turniTrovati: [Turno]?
        var errore: String?
        do {
            let lettore = try LettoreWAV(URL(fileURLWithPath: r.audio))
            switch r.compito ?? .testo {
            case .testo:
                testo = try sessione.run(try lettore.leggiTutto(), options: RunOptions(timestamps: .none, transcriptStyle: r.stile == .pulito ? .clean : .verbatim, language: r.lingua == "auto" ? nil : (r.lingua ?? "it")))
                    .text.trimmingCharacters(in: .whitespacesAndNewlines)
            case .parole:
                paroleTrovate = try parole(sessione, lettore)
            case .turni:
                guard let percorsoParlanti else { throw MotoreErrore.parlantiMancante }
                if parlanti == nil {
                    let m = try Model(path: percorsoParlanti)
                    parlanti = (m, try m.diarizeSession())
                }
                turniTrovati = try turni(parlanti!.sessione, lettore)
            }
        } catch let e as MotoreErrore {
            errore = e.messaggio
        } catch let e {
            errore = String(describing: e)
        }
        let ms = Int((ContinuousClock.now - inizio) / .milliseconds(1))
        var finale = Risposta(id: r.id, testo: errore == nil ? testo : nil, errore: errore, millisecondi: ms)
        if errore == nil {
            finale.parole = paroleTrovate
            finale.turni = turniTrovati
        }
        var uscita = try JSONEncoder().encode(finale)
        uscita.append(10)
        FileHandle.standardOutput.write(uscita)
    }
}

enum MotoreErrore: Error {
    case parlantiMancante
    var messaggio: String { "modello dei parlanti mancante" }
}

let argomenti = CommandLine.arguments
try servi(argomenti[1], argomenti.count > 2 ? argomenti[2] : nil)

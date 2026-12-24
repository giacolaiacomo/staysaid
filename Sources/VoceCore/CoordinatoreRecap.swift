import Foundation
import Observation

/// Writes the recaps, one meeting at a time, and never while something else heavy is going on.
@MainActor
@Observable
public final class CoordinatoreRecap {
    /// What the coordinator needs from the rest of the app.
    public struct Agganci: Sendable {
        /// The folder of a meeting, nil if it no longer exists.
        public var cartella: @Sendable (UUID) async -> URL?
        /// The transcript of a meeting, nil if it has none.
        public var testo: @Sendable (UUID) async -> TestoRiunione?
        /// True when no meeting is being recorded or transcribed: only then a recap may start.
        public var libero: @MainActor @Sendable () -> Bool
        /// Called right before the model starts: the place to ask the transcription engines to give memory back.
        public var prepara: @Sendable () async -> Void
        /// Opens the model, ready to answer, and says who it is.
        public var apri: @Sendable () async throws -> (sessione: any SessioneRecap, autore: RecapRiunione.Autore)
        /// Whether the person wants the few sentences on top.
        public var conRiassunto: @MainActor @Sendable () -> Bool

        public init(
            cartella: @escaping @Sendable (UUID) async -> URL?,
            testo: @escaping @Sendable (UUID) async -> TestoRiunione?,
            libero: @escaping @MainActor @Sendable () -> Bool,
            prepara: @escaping @Sendable () async -> Void,
            apri: @escaping @Sendable () async throws -> (sessione: any SessioneRecap, autore: RecapRiunione.Autore),
            conRiassunto: @escaping @MainActor @Sendable () -> Bool
        ) {
            self.cartella = cartella; self.testo = testo; self.libero = libero; self.prepara = prepara; self.apri = apri
            self.conRiassunto = conRiassunto
        }
    }

    /// Meetings waiting or being worked on. A meeting that isn't here is `.fermo`.
    public private(set) var stati: [UUID: StatoRecap] = [:]
    /// Grows every time a recap file is written, changed or removed: views read the file again when it changes.
    public private(set) var giro = 0

    @ObservationIgnored private let agganci: Agganci
    @ObservationIgnored private let attesa: Duration
    @ObservationIgnored private let archivio = ArchivioRecap()
    /// Meetings not started yet, in order.
    @ObservationIgnored private var coda: [UUID] = []
    /// The loop that empties the queue: at most one. It is never cancelled, only the work and the pauses inside it are.
    @ObservationIgnored private var ciclo: Task<Void, Never>?
    /// The pause between two looks at `agganci.libero`.
    @ObservationIgnored private var pausa: Task<Void, Never>?
    /// The meeting being worked on. Cancelling its task is the only way to stop it, and whoever cancels it has already
    /// taken the meeting out of `stati`: from then on that work must not touch `stati` again, because the same meeting
    /// may have been queued a second time.
    @ObservationIgnored private var corrente: (id: UUID, lavoro: Task<Void, Never>)?

    public init(agganci: Agganci, attesa: Duration = .seconds(2)) {
        self.agganci = agganci
        self.attesa = attesa
    }

    public func stato(_ id: UUID) -> StatoRecap { stati[id] ?? .fermo }

    /// Queues the recap of a meeting. Does nothing if it is already queued or running.
    public func chiedi(_ id: UUID) {
        switch stato(id) {
        case .inCoda, .inCorso: return
        case .fermo, .errore: break
        }
        stati[id] = .inCoda
        coda.append(id)
        if ciclo == nil { ciclo = Task { await svuotaCoda() } }
    }

    /// Takes a meeting out of the queue, or stops the work on it and closes the model.
    public func annulla(_ id: UUID) {
        guard stati.removeValue(forKey: id) != nil else { return }
        if let posto = coda.firstIndex(of: id) {
            coda.remove(at: posto)
            if coda.isEmpty { pausa?.cancel() }
        } else if let corrente, corrente.id == id {
            corrente.lavoro.cancel()
        }
    }

    /// The recap on disk, nil if there is none.
    public func leggi(_ id: UUID) async -> RecapRiunione? {
        guard let cartella = await agganci.cartella(id) else { return nil }
        return await archivio.leggi(in: cartella)
    }

    /// Removes one point from the recap on disk.
    public func togli(punto: UUID, da id: UUID) async {
        guard let cartella = await agganci.cartella(id) else { return }
        if await archivio.togli(punto, in: cartella) { giro += 1 }
    }

    /// Deletes the recap of a meeting.
    public func cancella(_ id: UUID) async {
        guard let cartella = await agganci.cartella(id) else { return }
        await archivio.cancella(in: cartella)
        giro += 1
    }

    /// Tells the views a recap may have changed on disk without the coordinator writing it (an assistant saved one).
    public func segnala() { giro += 1 }

    /// Returns when nothing is queued or running any more.
    public func attendi() async {
        while let ciclo { await ciclo.value }
    }

    /// Stops everything and closes the model: the app is quitting.
    public func chiudi() async {
        coda.removeAll()
        stati.removeAll()
        pausa?.cancel()
        guard let lavoro = corrente?.lavoro else { return }
        lavoro.cancel()
        await lavoro.value
    }

    // MARK: the work

    private func svuotaCoda() async {
        while !coda.isEmpty {
            guard agganci.libero() else {
                let attesa = attesa
                let riposo = Task { _ = try? await Task.sleep(for: attesa) }
                pausa = riposo
                await riposo.value
                pausa = nil
                continue
            }
            let id = coda.removeFirst()
            let lavoro = Task { await lavora(su: id) }
            corrente = (id, lavoro)
            await lavoro.value
            corrente = nil
        }
        // No suspension since the last look at the queue: a request can't fall between the two.
        ciclo = nil
    }

    private enum Esito {
        case scritto
        /// The meeting no longer exists.
        case sparita
        /// Something heavier came up: this meeting starts over later.
        case interrotto
    }

    private func lavora(su id: UUID) async {
        do {
            let esito = try await componi(id)
            // The file is there even if the cancellation came while it was being written.
            if case .scritto = esito { giro += 1 }
            guard !Task.isCancelled else { return }
            switch esito {
            case .scritto, .sparita:
                stati[id] = nil
            case .interrotto:
                stati[id] = .inCoda
                coda.insert(id, at: 0)
            }
        } catch {
            guard !Task.isCancelled else { return }
            stati[id] = .errore(error as? ErroreRecap ?? .nonParte)
        }
    }

    private func componi(_ id: UUID) async throws -> Esito {
        guard let cartella = await agganci.cartella(id) else { return .sparita }
        guard let testo = await agganci.testo(id) else { throw ErroreRecap.senzaTesto }
        let pezzi = ComponiRecap.pezzi(testo.righe)
        guard !pezzi.isEmpty else { throw ErroreRecap.senzaTesto }
        try Task.checkCancellation()
        await agganci.prepara()
        try Task.checkCancellation()
        stati[id] = .inCorso(0)

        let (sessione, autore) = try await agganci.apri()
        // From here on every road goes through one of the two `rilascia` below.
        let esito: RecapRiunione?
        do {
            esito = try await interroga(sessione, autore: autore, testo: testo, pezzi: pezzi, id: id)
        } catch {
            await rilascia(sessione)
            throw error
        }
        await rilascia(sessione)

        guard var recap = esito else { return .interrotto }
        try Task.checkCancellation()
        // A speaker may have got a name while the model was writing: the recap takes the labels the text has now.
        if let adesso = await agganci.testo(id), RecapRiunione.impronta(di: adesso) == recap.impronta {
            recap = Self.conEtichette(recap, prima: testo, adesso: adesso)
        }
        try Task.checkCancellation()
        try await archivio.scrivi(recap, in: cartella)
        return .scritto
    }

    /// The recap with every speaker label that changed between two readings of the same text.
    static func conEtichette(_ recap: RecapRiunione, prima: TestoRiunione, adesso: TestoRiunione) -> RecapRiunione {
        let nuove = Dictionary(adesso.righe.map { ($0.id, $0.chi) }, uniquingKeysWith: { primo, _ in primo })
        var cambi: [String: String] = [:], incerti: Set<String> = []
        for riga in prima.righe {
            guard let vecchia = riga.chi else { continue }
            // One line corrected is not a person renamed: the points move only when every line of a label moved, and to the same name.
            guard let nuova = nuove[riga.id] ?? nil, nuova != vecchia else {
                incerti.insert(vecchia)
                continue
            }
            if let gia = cambi[vecchia], gia != nuova { incerti.insert(vecchia) }
            cambi[vecchia] = nuova
        }
        for etichetta in incerti { cambi[etichetta] = nil }
        guard !cambi.isEmpty else { return recap }
        // Through placeholders, so that two people who swap names don't end up as one.
        var copia = recap
        let ordinati = cambi.sorted { $0.key < $1.key }
        for (i, cambio) in ordinati.enumerated() { copia = copia.rinominato(da: cambio.key, a: "\u{1}\(i)\u{1}") }
        for (i, cambio) in ordinati.enumerated() { copia = copia.rinominato(da: "\u{1}\(i)\u{1}", a: cambio.value) }
        return copia
    }

    /// Asks the model everything there is to ask. Nil if the Mac stopped being free halfway.
    private func interroga(
        _ sessione: any SessioneRecap, autore: RecapRiunione.Autore, testo: TestoRiunione,
        pezzi: [[TestoRiunione.Riga]], id: UUID
    ) async throws -> RecapRiunione? {
        // The model may have opened without noticing the cancellation.
        try Task.checkCancellation()
        let lingua = ComponiRecap.lingua(di: testo.righe)
        let nomi = Set(testo.righe.filter { !$0.testo.isEmpty }.compactMap(\.chi)).sorted()
        let conRiassunto = agganci.conRiassunto()

        // Two requests a chunk, then the choice among the key points and the summary.
        let passi = Double(pezzi.count * ComponiRecap.Cerca.allCases.count + (conRiassunto ? 2 : 1))
        var fatti = 0.0
        var trovati: [PuntoRecap] = []
        for (i, pezzo) in pezzi.enumerated() {
            for cerca in ComponiRecap.Cerca.allCases {
                let domanda = ComponiRecap.domanda(pezzo: pezzo, parte: i + 1, di: pezzi.count, nomi: nomi, lingua: lingua, cerca: cerca)
                guard let risposta = try await leggibile(domanda, da: sessione) else { return nil }
                trovati += ComponiRecap.punti(dalla: risposta, pezzo: pezzo, lingua: lingua)
                fatti += 1
                stati[id] = .inCorso(fatti / passi)
            }
        }
        var punti = ComponiRecap.unisci(trovati)
        let tetto = ComponiRecap.tetto(secondi: testo.righe.last?.tempo ?? 0)
        if let domanda = ComponiRecap.domandaScelta(punti, tetto: tetto, lingua: lingua) {
            guard let risposta = try await manda(domanda, a: sessione) else { return nil }
            try Task.checkCancellation()
            punti = ComponiRecap.scelti(dalla: risposta, tra: punti, tetto: tetto)
        }
        stati[id] = .inCorso((fatti + 1) / passi)

        var riassunto: String?
        if conRiassunto, !punti.isEmpty {
            let domanda = ComponiRecap.domandaRiassunto(punti, lingua: lingua)
            // An empty answer gets a second chance, not a third.
            for _ in 0..<2 where riassunto == nil {
                guard let risposta = try await manda(domanda, a: sessione) else { return nil }
                try Task.checkCancellation()
                let pulita = risposta.trimmingCharacters(in: .whitespacesAndNewlines)
                if !pulita.isEmpty { riassunto = pulita }
            }
        }
        return RecapRiunione(autore: autore, punti: punti, riassunto: riassunto, impronta: RecapRiunione.impronta(di: testo))
    }

    /// An answer that can be read, or nil if the Mac stopped being free. An answer with nothing to read is asked again once.
    private func leggibile(_ domanda: DomandaRecap, da sessione: any SessioneRecap) async throws -> String? {
        guard let risposta = try await manda(domanda, a: sessione) else { return nil }
        try Task.checkCancellation()
        if ComponiRecap.siLegge(risposta) { return risposta }
        // At temperature zero the model would write the same thing again: the second try gets a little freedom.
        var seconda = domanda
        seconda.temperatura = 0.4
        guard let ritentata = try await manda(seconda, a: sessione) else { return nil }
        try Task.checkCancellation()
        // Better no recap than an empty one over the recap that was there.
        guard ComponiRecap.siLegge(ritentata) else { throw ErroreRecap.illeggibile }
        return ritentata
    }

    /// The model's answer, or nil if a recording or a transcription began while it was writing: the request is dropped
    /// there, not left to finish, so that the model gives its memory back at once.
    private func manda(_ domanda: DomandaRecap, a sessione: any SessioneRecap) async throws -> String? {
        guard agganci.libero() else { return nil }
        let richiesta = Task { try await sessione.rispondi(domanda) }
        let libero = agganci.libero, attesa = attesa
        let guardia = Task { @MainActor in
            while !Task.isCancelled {
                _ = try? await Task.sleep(for: attesa)
                guard !Task.isCancelled else { break }
                if !libero() {
                    richiesta.cancel()
                    return true
                }
            }
            return false
        }
        do {
            let risposta = try await withTaskCancellationHandler { try await richiesta.value } onCancel: { richiesta.cancel() }
            guardia.cancel()
            return risposta
        } catch {
            guardia.cancel()
            // Stopped by the guard, not by the person: the meeting goes back in the queue.
            if await guardia.value, !Task.isCancelled { return nil }
            throw error
        }
    }

    /// Closes the model from a task of its own: the work around it may be cancelled, and closing must not be cut short by that.
    private func rilascia(_ sessione: any SessioneRecap) async {
        await Task { await sessione.chiudi() }.value
    }
}

/// The recap files, off the main actor and one operation at a time: two points removed in a row must not overwrite each other.
private actor ArchivioRecap {
    func leggi(in cartella: URL) -> RecapRiunione? { RecapRiunione.leggi(in: cartella) }

    func scrivi(_ recap: RecapRiunione, in cartella: URL) throws {
        // The last moment a cancelled recap can still be kept off the disk.
        try Task.checkCancellation()
        try recap.scrivi(in: cartella)
    }

    /// False if the recap or the point isn't there.
    func togli(_ punto: UUID, in cartella: URL) -> Bool {
        guard var recap = RecapRiunione.leggi(in: cartella), recap.punti.contains(where: { $0.id == punto }) else { return false }
        recap.punti.removeAll { $0.id == punto }
        do { try recap.scrivi(in: cartella) } catch { return false }
        return true
    }

    func cancella(in cartella: URL) { RecapRiunione.cancella(in: cartella) }
}

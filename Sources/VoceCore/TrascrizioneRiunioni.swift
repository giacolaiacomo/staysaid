import Foundation
import Observation

/// Transcribes finished meetings, one at a time, in the background.
@MainActor @Observable
public final class TrascrizioneRiunioni {
    /// Meeting being processed, if any.
    public private(set) var inCorso: UUID?
    /// Called on every change in the store, to refresh the list.
    @ObservationIgnored public var suCambio: (() -> Void)?
    /// Short notices: text and whether it's an error.
    @ObservationIgnored public var suAvviso: ((String, Bool) -> Void)?
    /// A meeting's text has been written.
    @ObservationIgnored public var suTrascritta: ((UUID) -> Void)?

    /// From one audio file to another: WAV→m4a compression and m4a→WAV expansion.
    typealias Conversione = @Sendable (URL, URL) async throws -> Void

    @ObservationIgnored private let archivio: ArchivioRiunioni
    @ObservationIgnored private let motore: any MotoreRiunioni
    @ObservationIgnored private let separatore: any SeparatoreVoce
    @ObservationIgnored private let dizionario: @Sendable () async -> Dizionario
    @ObservationIgnored private let cartellaTesti: @MainActor () -> URL
    @ObservationIgnored private let comprimi: Conversione
    @ObservationIgnored private let espandi: Conversione
    @ObservationIgnored private let cartellaTemporanea: URL

    private struct InFila { let id: UUID; let forzata: Bool }
    @ObservationIgnored private var fila: [InFila] = []
    /// `controlla()` requested: the worker scans between meetings, so it never sees stale state.
    @ObservationIgnored private var daControllare = false
    @ObservationIgnored private var lavoro: Task<Void, Never>?
    /// Meeting whose text is still to be written. After saving, `inCorso` stays for voices and compression,
    /// but the text is there: names and corrections go to the file, not wait for a save that won't come.
    @ObservationIgnored private var testoInArrivo: UUID?

    nonisolated static let durataMinima: TimeInterval = 3
    /// Beyond this gap, the text's modification date means someone has touched it.
    nonisolated static let tolleranzaModifica: TimeInterval = 2
    nonisolated static let nomeRegistro = "trascrizione.json"

    /// `cartellaTesti` is read for each meeting: the user can change it.
    public convenience init(archivio: ArchivioRiunioni, motore: any MotoreRiunioni, separatore: any SeparatoreVoce,
                            dizionario: @escaping @Sendable () async -> Dizionario, cartellaTesti: @escaping @MainActor () -> URL) {
        self.init(archivio: archivio, motore: motore, separatore: separatore, dizionario: dizionario, cartellaTesti: cartellaTesti,
                  comprimi: { try await AudioCompresso.comprimi($0, in: $1) },
                  espandi: { try await AudioCompresso.espandi($0, in: $1) },
                  cartellaTemporanea: FileManager.default.temporaryDirectory)
    }

    /// Compression, expansion and temporary folder are replaceable because tests must not use AAC.
    init(archivio: ArchivioRiunioni, motore: any MotoreRiunioni, separatore: any SeparatoreVoce,
         dizionario: @escaping @Sendable () async -> Dizionario, cartellaTesti: @escaping @MainActor () -> URL,
         comprimi: @escaping Conversione, espandi: @escaping Conversione, cartellaTemporanea: URL) {
        self.archivio = archivio
        self.motore = motore
        self.separatore = separatore
        self.dizionario = dizionario
        self.cartellaTesti = cartellaTesti
        self.comprimi = comprimi
        self.espandi = espandi
        self.cartellaTemporanea = cartellaTemporanea
    }

    /// Queues all finished, not yet transcribed meetings. To be called at launch and when a meeting closes.
    public func controlla() {
        daControllare = true
        avviaLavoro()
    }

    /// Transcribes a meeting again, even one already done or failed.
    public func riprova(_ id: UUID) {
        guard id != inCorso, !fila.contains(where: { $0.id == id }) else { return }
        fila.append(InFila(id: id, forzata: true))
        avviaLavoro()
    }

    /// Waits for the work to finish, including what was requested meanwhile.
    func attendi() async {
        while let l = lavoro { await l.value }
    }

    // MARK: queue

    private func avviaLavoro() {
        guard lavoro == nil else { return }
        lavoro = Task { await self.gira() }
    }

    private func gira() async {
        // Keeps the app awake while working without preventing the Mac from sleeping.
        let attivita = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Trascrizione delle riunioni")
        defer {
            ProcessInfo.processInfo.endActivity(attivita)
            lavoro = nil
        }
        while true {
            if daControllare {
                daControllare = false
                await mettiInFila()
            }
            guard !fila.isEmpty else { return }
            let voce = fila.removeFirst()
            inCorso = voce.id
            testoInArrivo = voce.id
            await trascrivi(voce)
            testoInArrivo = nil
            inCorso = nil
        }
    }

    private func mettiInFila() async {
        let tutte = await archivio.riunioni().sorted { $0.inizio < $1.inizio }
        for r in tutte where Self.daTrascrivere(r) && r.id != inCorso && !fila.contains(where: { $0.id == r.id }) {
            fila.append(InFila(id: r.id, forzata: false))
        }
    }

    nonisolated static func daTrascrivere(_ r: Riunione) -> Bool {
        guard r.stato != .inCorso, r.durata >= durataMinima else { return false }
        switch r.trascrizione {
        case nil, .daFare, .inCorso: return true
        case .fatta, .fallita: return false
        }
    }

    private func cerca(_ id: UUID) async -> Riunione? {
        await archivio.riunioni().first { $0.id == id }
    }

    // MARK: one meeting

    private func trascrivi(_ voce: InFila) async {
        let id = voce.id
        guard let riunione = await cerca(id), riunione.stato != .inCorso,
              voce.forzata || Self.daTrascrivere(riunione) else { return }
        do {
            try await archivio.aggiorna(id, trascrizione: .inCorso)
        } catch {
            return
        }
        // Voice prints being recovered for this meeting come from the old text: they aren't written.
        if inRecupero == id { inRecupero = nil }
        suCambio?()

        let temporanea = cartellaTemporanea.appendingPathComponent("voce-trascrizione-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporanea) }

        let microfono = await archivio.audio(per: id, traccia: .microfono)
        let sistema = await archivio.audio(per: id, traccia: .sistema)
        let dizionario = await self.dizionario()
        let esito = await Self.elabora(riunione, microfono: microfono, sistema: sistema, temporanea: temporanea,
                                       motore: motore, separatore: separatore, espandi: espandi, dizionario: dizionario)
        switch esito {
        case .failure(let errore): await fallisci(id, errore.messaggio)
        case .success(let prodotto): await salva(riunione, prodotto)
        }
    }

    private func salva(_ riunione: Riunione, _ prodotto: Prodotto) async {
        let id = riunione.id
        // Deleted during the work: no text and no notices.
        // Read again: the name may have arrived while transcribing.
        guard let attuale = await cerca(id) else { return }
        let cartella = cartellaTesti()
        let registro = await archivio.cartella(per: id).appendingPathComponent(Self.nomeRegistro)
        let nome = Self.nomeSicuro(ComponiRiunione.nomeFile(attuale))
        let precedente = attuale.testo
        // People's names may have arrived meanwhile too.
        let markdown = ComponiRiunione.conPersone(ComponiRiunione.conTitolo(prodotto.markdown, attuale),
                                                  da: riunione.persone, a: attuale.persone)
        let scritto = await Task.detached(priority: .utility) {
            TrascrizioneRiunioni.scriviTesto(markdown, cartella: cartella, nome: nome, precedente: precedente, registro: registro)
        }.value
        guard let scritto else {
            await fallisci(id, ErroreGiro.scrittura.messaggio)
            return
        }
        // Word timings live next to the audio: without them the reader only follows the start of each line.
        let fileTempi = registro.deletingLastPathComponent().appendingPathComponent(TempiBattuta.nomeFile)
        if let tempi = prodotto.tempi { try? tempi.write(to: fileTempi, options: .atomic) } else { try? FileManager.default.removeItem(at: fileTempi) }

        do {
            try await archivio.aggiorna(id, trascrizione: .fatta, testo: scritto.url.path)
        } catch {
            guard await cerca(id) != nil else {
                if scritto.nuovo { try? FileManager.default.removeItem(at: scritto.url) }
                return
            }
            // The text is there but the state wasn't saved: the audio stays as is, retried next time.
            suCambio?()
            avviso("Trascrizione pronta", errore: false)
            return
        }
        testoInArrivo = nil
        suCambio?()
        avviso("Trascrizione pronta", errore: false)
        suTrascritta?(id)
        if prodotto.senzaTurni { avviso("Trascritta senza distinguere le persone", errore: false) }
        // Before compression: the WAV is needed.
        await salvaVoci(id, prodotto)
        await comprimiTracce(id)
    }

    // MARK: voices across meetings

    /// Whoever computes voice prints, asked at each meeting: nil if the feature is off or the model is missing.
    @ObservationIgnored public var calcolatoreImpronte: (@MainActor () -> (any CalcolatoreImpronte)?)?

    /// Grows at each `cancellaVoci()`: a computation started earlier must not rewrite what the user removed.
    @ObservationIgnored private var cancellazioni = 0
    @ObservationIgnored private var recupero: Task<Void, Never>?
    /// `recuperaVoci()` requested: if it arrives during a recovery, another round runs.
    @ObservationIgnored private var daRecuperare = false
    /// Meeting whose voice prints are being recovered; becomes nil if it gets transcribed again meanwhile.
    @ObservationIgnored private var inRecupero: UUID?

    /// The `Persona N sounds like Sara` suggestions for a transcribed meeting. Empty if it has no voice prints.
    public func proposteVoci(per id: UUID) async -> [PropostaVoce] {
        guard calcolatoreImpronte?() != nil else { return [] }
        let tutte = await archivio.riunioni()
        guard let riunione = tutte.first(where: { $0.id == id }) else { return [] }
        let cartella = await archivio.cartella(per: id)
        var altre: [(riunione: Riunione, cartella: URL)] = []
        for r in tutte where r.id != id { altre.append((r, await archivio.cartella(per: r.id))) }
        return await Self.proposte(per: riunione, in: cartella, altre: altre)
    }

    /// The user said yes: all of that person's lines take the name.
    public func confermaVoce(_ id: UUID, numero: Int, nome: String) async {
        await rinominaPersona(id, numero: numero, nome: nome)
    }

    /// The user said no: that suggestion doesn't come back for that person in that meeting.
    public func rifiutaVoce(_ id: UUID, numero: Int, nome: String) async {
        await Self.aggiungiRifiuto(numero: numero, nome: nome, in: await archivio.cartella(per: id))
        suCambio?()
    }

    /// All pending suggestions, newest meeting first: to confirm them from one place.
    public func vociDaConfermare() async -> [VoceDaConfermare] {
        guard calcolatoreImpronte?() != nil else { return [] }
        var coppie: [(riunione: Riunione, cartella: URL)] = []
        for r in await archivio.riunioni() { coppie.append((r, await archivio.cartella(per: r.id))) }
        return await Self.daConfermare(coppie)
    }

    private nonisolated static func daConfermare(_ coppie: [(riunione: Riunione, cartella: URL)]) async -> [VoceDaConfermare] {
        var conVoci: [(riunione: Riunione, voci: VociRiunione)] = []
        for coppia in coppie {
            if let voci = VociRiunione.leggi(in: coppia.cartella) { conVoci.append((coppia.riunione, voci)) }
        }
        var trovate: [VoceDaConfermare] = []
        for (riunione, voci) in conVoci.sorted(by: { $0.riunione.inizio > $1.riunione.inizio }) where !voci.impronte.isEmpty {
            let note = ConfrontoVoci.note(da: conVoci, esclusa: riunione.id, modello: voci.modello)
            let proposte = ConfrontoVoci.proposte(riunione: riunione, voci: voci, note: note)
            guard !proposte.isEmpty else { continue }
            let markdown = riunione.testo.flatMap { try? String(contentsOf: URL(fileURLWithPath: $0), encoding: .utf8) } ?? ""
            for proposta in proposte {
                let estratto = ConfrontoVoci.estratto(markdown: markdown, numero: proposta.numero, persone: riunione.persone ?? [:])
                trovate.append(VoceDaConfermare(riunione: riunione.id, proposta: proposta, estratto: estratto?.testo ?? "", tempo: estratto?.tempo ?? 0, fine: estratto?.fine ?? 0))
            }
        }
        return trovate
    }

    /// The voices with a name and a voice print, alphabetically: those the app can suggest.
    public func vociConosciute() async -> [VoceConosciuta] {
        var coppie: [(riunione: Riunione, cartella: URL)] = []
        for r in await archivio.riunioni() { coppie.append((r, await archivio.cartella(per: r.id))) }
        return await Self.conosciute(coppie)
    }

    /// Removes the voice prints tied to a name, in all meetings. The name stays written in the texts.
    public func dimenticaVoce(_ nome: String) async {
        cancellazioni += 1
        var coppie: [(riunione: Riunione, cartella: URL)] = []
        for r in await archivio.riunioni() { coppie.append((r, await archivio.cartella(per: r.id))) }
        await Self.dimentica(nome, in: coppie)
        suCambio?()
    }

    private nonisolated static func conosciute(_ coppie: [(riunione: Riunione, cartella: URL)]) async -> [VoceConosciuta] {
        var conta: [String: Int] = [:]
        for (riunione, cartella) in coppie {
            guard let voci = VociRiunione.leggi(in: cartella) else { continue }
            let nomi = ConfrontoVoci.note(da: [(riunione, voci)], esclusa: UUID(), modello: ImpronteCoreML.nomeModello).map(\.nome)
            for nome in Set(nomi) { conta[nome, default: 0] += 1 }
        }
        return conta.map { VoceConosciuta(nome: $0.key, riunioni: $0.value) }
            .sorted { $0.nome.localizedCaseInsensitiveCompare($1.nome) == .orderedAscending }
    }

    private nonisolated static func dimentica(_ nome: String, in coppie: [(riunione: Riunione, cartella: URL)]) async {
        for (riunione, cartella) in coppie {
            guard var voci = VociRiunione.leggi(in: cartella) else { continue }
            let numeri = (riunione.persone ?? [:]).filter { $0.value == nome }.map(\.key)
            guard numeri.contains(where: { voci.impronte[$0] != nil }) else { continue }
            for numero in numeri { voci.impronte[numero] = nil }
            // The file stays, even empty: recovery doesn't recompute what the user removed.
            try? voci.scrivi(in: cartella)
        }
    }

    /// Removes the voice prints of all meetings. Names already written stay.
    public func cancellaVoci() async {
        cancellazioni += 1
        daRecuperare = false
        for r in await archivio.riunioni() {
            let cartella = await archivio.cartella(per: r.id)
            await Self.cancellaFileVoci(in: cartella)
            // A file with no voice prints replaces the removed one: recovery skips the meeting and deleted voices
            // don't come back by themselves. Only a new transcription brings them back.
            if r.trascrizione == .fatta { await Self.segnaSenzaVoci(in: cartella) }
        }
        suCambio?()
    }

    /// Computes in the background the voice prints of transcribed meetings lacking them, one at a time, after the queue.
    public func recuperaVoci() {
        daRecuperare = true
        guard recupero == nil else { return }
        recupero = Task(priority: .utility) { await self.giraRecupero() }
    }

    /// Waits for voice recovery to finish.
    func attendiRecupero() async {
        while let r = recupero { await r.value }
    }

    private func giraRecupero() async {
        defer { recupero = nil }
        while daRecuperare {
            daRecuperare = false
            let prima = cancellazioni
            for r in await archivio.riunioni() where r.trascrizione == .fatta && r.testo != nil {
                guard await recupera(r.id, cancellazioni: prima) else { break }
            }
        }
    }

    /// False if recovery must stop: feature off or voice prints deleted.
    private func recupera(_ id: UUID, cancellazioni prima: Int) async -> Bool {
        let cartella = await archivio.cartella(per: id)
        guard await Self.leggiVoci(in: cartella) == nil else { return true }
        // Never alongside a transcription: `lavoro` exists as long as one is running or queued.
        while lavoro != nil { try? await Task.sleep(for: .seconds(2)) }
        guard cancellazioni == prima, let calcolatore = calcolatoreImpronte?() else { return false }
        inRecupero = id
        defer { inRecupero = nil }
        // While waiting it may have been deleted, or transcribed again with its own voice prints.
        guard let riunione = await cerca(id), riunione.trascrizione == .fatta, let testo = riunione.testo,
              await Self.leggiVoci(in: cartella) == nil else { return true }

        let valide = { @MainActor in self.inRecupero == id && self.vociAncoraVolute(dopo: prima) }
        guard let audio = await archivio.audio(per: id, traccia: .sistema),
              let tratti = await Self.trattiSalvati(testo: testo, cartella: cartella, persone: riunione.persone ?? [:]),
              !tratti.isEmpty else {
            // An empty file, so it isn't retried at every launch.
            await scriviVoci(VociRiunione(modello: ImpronteCoreML.nomeModello), in: cartella, se: valide)
            return true
        }
        let temporanea = cartellaTemporanea.appendingPathComponent("voce-impronte-\(UUID().uuidString)", isDirectory: true)
        // If the computation fails nothing is written: it's retried next time.
        if let impronte = await Self.impronte(audio, tratti: tratti, calcolatore: calcolatore, temporanea: temporanea, espandi: espandi) {
            await scriviVoci(Self.voci(impronte), in: cartella, se: valide)
            suCambio?()
        }
        return true
    }

    /// Voice prints of a just-transcribed meeting. Any error is ignored: the transcription already succeeded.
    private nonisolated static func segnaSenzaVoci(in cartella: URL) async {
        try? VociRiunione(modello: ImpronteCoreML.nomeModello).scrivi(in: cartella)
    }

    private func salvaVoci(_ id: UUID, _ prodotto: Prodotto) async {
        let prima = cancellazioni
        let cartella = await archivio.cartella(per: id)
        // The old voice prints match the old numbers: remove them right away, even if the feature is off or the computation
        // fails. Otherwise a name would stay tied to the wrong voice.
        await Self.cancellaFileVoci(in: cartella)
        guard let calcolatore = calcolatoreImpronte?() else { return }
        if let wav = prodotto.wavSistema {
            let tratti = await Self.tratti(prodotto.battute)
            if !tratti.isEmpty, let impronte = try? await calcolatore.impronte(wav: wav, tratti: tratti) {
                await scriviVoci(Self.voci(impronte), in: cartella, se: { self.vociAncoraVolute(dopo: prima) })
            }
        }
        suCambio?()
    }

    private func vociAncoraVolute(dopo prima: Int) -> Bool { cancellazioni == prima && calcolatoreImpronte?() != nil }

    /// Writes the voice prints if still valid. Checked again afterwards: deletion can arrive during the write.
    private func scriviVoci(_ voci: VociRiunione, in cartella: URL, se valide: @MainActor () -> Bool) async {
        guard valide() else { return }
        await Self.scriviFileVoci(voci, in: cartella)
        if !valide() { await Self.cancellaFileVoci(in: cartella) }
    }

    // MARK: voice files, off the main actor

    /// One change at a time: a "no" reads and rewrites the file, and must not lose the previous one or recreate a deleted file.
    private nonisolated static let bloccoVoci = NSLock()

    private nonisolated static func leggiVoci(in cartella: URL) async -> VociRiunione? { VociRiunione.leggi(in: cartella) }

    private nonisolated static func scriviFileVoci(_ voci: VociRiunione, in cartella: URL) async {
        bloccoVoci.withLock { _ = try? voci.scrivi(in: cartella) }
    }

    private nonisolated static func cancellaFileVoci(in cartella: URL) async {
        bloccoVoci.withLock { VociRiunione.cancella(in: cartella) }
    }

    private nonisolated static func aggiungiRifiuto(numero: Int, nome: String, in cartella: URL) async {
        bloccoVoci.withLock {
            guard var voci = VociRiunione.leggi(in: cartella) else { return }
            let chiave = String(numero)
            guard !voci.rifiutate[chiave, default: []].contains(nome) else { return }
            voci.rifiutate[chiave, default: []].append(nome)
            try? voci.scrivi(in: cartella)
        }
    }

    private nonisolated static func proposte(per riunione: Riunione, in cartella: URL,
                                             altre: [(riunione: Riunione, cartella: URL)]) async -> [PropostaVoce] {
        guard let voci = VociRiunione.leggi(in: cartella) else { return [] }
        var conVoci: [(riunione: Riunione, voci: VociRiunione)] = []
        for altra in altre {
            if let sue = VociRiunione.leggi(in: altra.cartella) { conVoci.append((altra.riunione, sue)) }
        }
        let note = ConfrontoVoci.note(da: conVoci, esclusa: riunione.id, modello: voci.modello)
        return ConfrontoVoci.proposte(riunione: riunione, voci: voci, note: note)
    }

    private nonisolated static func voci(_ impronte: [Int: [Float]]) -> VociRiunione {
        VociRiunione(modello: ImpronteCoreML.nomeModello,
                     impronte: Dictionary(uniqueKeysWithValues: impronte.map { (String($0.key), $0.value) }))
    }

    private nonisolated static func tratti(_ battute: [Battuta]) async -> [Int: [TrattoVoce]] { ConfrontoVoci.tratti(da: battute) }

    /// The stretches of an already transcribed meeting. Nil if text or timings are missing, or don't match.
    private nonisolated static func trattiSalvati(testo: String, cartella: URL, persone: [String: String]) async -> [Int: [TrattoVoce]]? {
        guard let markdown = try? String(contentsOf: URL(fileURLWithPath: testo), encoding: .utf8) else { return nil }
        if let dati = try? Data(contentsOf: cartella.appendingPathComponent(TempiBattuta.nomeFile)),
           let tempi = try? JSONDecoder().decode([TempiBattuta].self, from: dati),
           let precisi = ConfrontoVoci.tratti(markdown: markdown, tempi: tempi, persone: persone) {
            return precisi
        }
        // Meetings transcribed before word-by-word timings, or with hand-corrected text: line starts are enough.
        return ConfrontoVoci.tratti(markdown: markdown, persone: persone)
    }

    /// Nil if the audio can't be expanded or the computation fails.
    private nonisolated static func impronte(_ audio: URL, tratti: [Int: [TrattoVoce]], calcolatore: any CalcolatoreImpronte,
                                             temporanea: URL, espandi: Conversione) async -> [Int: [Float]]? {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: temporanea) }
        guard (try? fm.createDirectory(at: temporanea, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              let wav = await comeWAV(audio, traccia: .sistema, in: temporanea, espandi: espandi) else { return nil }
        return try? await calcolatore.impronte(wav: wav, tratti: tratti)
    }

    // MARK: name

    /// Names the meeting; empty removes it. If the text exists, the file takes the new name and its title changes.
    public func rinomina(_ id: UUID, nome: String) async {
        guard let riunione = await cerca(id) else { return }
        let pulito = Riunione.nomePulito(nome)
        guard pulito != riunione.nome else { return }
        do {
            try await archivio.rinomina(id, nome: pulito)
        } catch {
            avviso("Nome non salvato", errore: true)
            return
        }
        await aggiornaTesto(id, personePrima: riunione.persone)
        suCambio?()
    }

    /// Brings into the already written file the name and people the meeting has now.
    /// While transcribing, the file doesn't exist yet or is about to be rewritten: it takes them on save.
    private func aggiornaTesto(_ id: UUID, personePrima: [String: String]?) async {
        guard testoInArrivo != id, let attuale = await cerca(id), attuale.trascrizione == .fatta, let percorso = attuale.testo else { return }
        let registro = await archivio.cartella(per: id).appendingPathComponent(Self.nomeRegistro)
        let nomeFile = Self.nomeSicuro(ComponiRiunione.nomeFile(attuale))
        let nuovo = await Task.detached(priority: .userInitiated) {
            TrascrizioneRiunioni.rinominaTesto(percorso, nome: nomeFile, riunione: attuale, personePrima: personePrima,
                                               registro: registro)
        }.value
        guard let nuovo else { return }
        if nuovo.path != percorso { try? await archivio.spostaTesto(id, testo: nuovo.path) }
        // The recap carries the same labels as the text: every road that renames a person passes from here.
        let cartella = registro.deletingLastPathComponent()
        let cambiato = await Task.detached(priority: .userInitiated) {
            TrascrizioneRiunioni.rinominaRecap(in: cartella, da: personePrima, a: attuale.persone)
        }.value
        if cambiato { SegnaleRecap.manda(id) }
    }

    /// Brings the people's names into the meeting's recap. False if there is no recap or nothing changed in it.
    private nonisolated static func rinominaRecap(in cartella: URL, da vecchie: [String: String]?, a nuove: [String: String]?) -> Bool {
        // The label is the one the text gets: asked of the same code that writes it there.
        func etichetta(_ numero: String, _ persone: [String: String]?) -> String? {
            TestoRiunione.leggi(ComponiRiunione.conPersone("[00:00] **Persona \(numero):** -", da: nil, a: persone)).righe.first?.chi
        }
        let cambi = Set((vecchie ?? [:]).keys).union((nuove ?? [:]).keys).compactMap { numero -> (prima: String, dopo: String)? in
            guard let prima = etichetta(numero, vecchie), let dopo = etichetta(numero, nuove), prima != dopo else { return nil }
            return (prima: prima, dopo: dopo)
        }.sorted { $0.prima.count > $1.prima.count }
        guard !cambi.isEmpty, let recap = RecapRiunione.leggi(in: cartella) else { return false }
        // Through a private character per person, so two people who swap names don't end up as one.
        let segnaposto = cambi.indices.map { String(UnicodeScalar(UInt32(0xE000 + $0)) ?? "\u{E000}") }
        var nuovo = recap
        for (n, cambio) in cambi.enumerated() { nuovo = nuovo.rinominato(da: cambio.prima, a: segnaposto[n]) }
        for (n, cambio) in cambi.enumerated() { nuovo = nuovo.rinominato(da: segnaposto[n], a: cambio.dopo) }
        guard nuovo != recap else { return false }
        return (try? nuovo.scrivi(in: cartella)) != nil
    }

    // MARK: outcomes

    /// Applies what another program derived from the text: people's names, and the title if the meeting has no name.
    /// Returns false if the outcome matches no meeting or has already been applied.
    @discardableResult
    public func applica(_ esito: EsitoRiunione) async -> Bool {
        guard let riunione = await archivio.riunioni().first(where: { $0.codice == esito.riunione.lowercased() }),
              esito.versione > (riunione.versioneEsito ?? 0) else { return false }
        let id = riunione.id
        do {
            try await archivio.registraEsito(id, persone: esito.personePulite, versione: esito.versione)
            // A name given by the user or the calendar is left alone.
            if riunione.nome == nil, let titolo = esito.titolo.flatMap(Riunione.nomePulito) {
                try await archivio.rinomina(id, nome: titolo)
            }
        } catch {
            return false
        }
        await aggiornaTesto(id, personePrima: riunione.persone)
        suCambio?()
        return true
    }

    /// Name given by hand to a person in the meeting: applies to all their lines, in the file and in the store.
    /// The outcome version doesn't change: an identification arriving later from outside can still correct it.
    public func rinominaPersona(_ id: UUID, numero: Int, nome: String) async {
        guard let riunione = await archivio.riunioni().first(where: { $0.id == id }) else { return }
        let pulito = EsitoRiunione(riunione: riunione.codice, versione: 0, persone: [String(numero): nome]).personePulite
        guard !pulito.isEmpty else { return }
        let persone = (riunione.persone ?? [:]).merging(pulito) { _, nuovo in nuovo }
        do {
            try await archivio.registraEsito(id, persone: persone, versione: riunione.versioneEsito ?? 0)
        } catch {
            return
        }
        await aggiornaTesto(id, personePrima: riunione.persone)
        suCambio?()
    }

    /// Corrects a line in the file: text, speaker, or both. From then on the file counts as hand-edited:
    /// a new transcription writes another one and the corrections stay. False if the file couldn't be written.
    @discardableResult
    public func correggi(_ id: UUID, riga: Int, testo: String? = nil, chi: String? = nil) async -> Bool {
        guard testoInArrivo != id, let riunione = await cerca(id), riunione.trascrizione == .fatta, let percorso = riunione.testo else { return false }
        let registro = await archivio.cartella(per: id).appendingPathComponent(Self.nomeRegistro)
        let scritto = await Task.detached(priority: .userInitiated) {
            TrascrizioneRiunioni.correggiTesto(percorso, riga: riga, testo: testo, chi: chi, registro: registro)
        }.value
        if scritto { suCambio?() } else { avviso("Correzione non salvata", errore: true) }
        return scritto
    }

    /// Reads and applies the outcomes left in `cartella`, one JSON file per meeting, and removes them.
    /// An unreadable file is removed anyway: its writer rewrites it whole, with a temporary file and rename.
    public func leggiEsiti(in cartella: URL) async {
        let fm = FileManager.default
        guard let file = try? fm.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil) else { return }
        for url in file where url.pathExtension == "json" && !url.lastPathComponent.hasPrefix(".") {
            if let dati = try? Data(contentsOf: url), dati.count <= 64_000,
               let esito = try? JSONDecoder().decode(EsitoRiunione.self, from: dati) {
                await applica(esito)
            }
            try? fm.removeItem(at: url)
        }
    }

    private func fallisci(_ id: UUID, _ messaggio: String) async {
        do {
            try await archivio.aggiorna(id, trascrizione: .fallita, errore: messaggio)
        } catch {
            // Gone during the work: silently discarded.
            guard await cerca(id) != nil else { return }
        }
        suCambio?()
        avviso(messaggio, errore: true)
    }

    /// Only once the text is saved: the WAVs in the meeting folder become m4a. On failure the WAV stays, no notice.
    private func comprimiTracce(_ id: UUID) async {
        let cartella = await archivio.cartella(per: id).resolvingSymlinksInPath().path
        var cambiato = false
        for traccia in Traccia.allCases {
            guard let wav = await archivio.audio(per: id, traccia: traccia), wav.pathExtension.lowercased() == "wav",
                  wav.deletingLastPathComponent().resolvingSymlinksInPath().path == cartella else { continue }
            let m4a = wav.deletingPathExtension().appendingPathExtension("m4a")
            do {
                try await comprimi(wav, m4a)
                try? FileManager.default.removeItem(at: wav)
                cambiato = true
            } catch {
                try? FileManager.default.removeItem(at: m4a)
            }
        }
        if cambiato { suCambio?() }
    }

    private func avviso(_ testo: String, errore: Bool) { suAvviso?(testo, errore) }

    // MARK: work off the main actor

    private enum ErroreGiro: Error {
        case audioMancante, motoreFermo, nonRiuscita, scrittura

        var messaggio: String {
            switch self {
            case .audioMancante: "Audio mancante"
            case .motoreFermo: "Il motore non risponde"
            case .nonRiuscita: "Trascrizione non riuscita"
            case .scrittura: "Non riesco a scrivere nella cartella dei testi"
            }
        }

        static func delMotore(_ errore: any Error) -> ErroreGiro {
            (errore as? ErroreMotore) == .tempoScaduto ? .motoreFermo : .nonRiuscita
        }
    }

    private struct Prodotto: Sendable {
        let markdown: String
        let senzaTurni: Bool
        /// Word timings, line by line, ready for disk.
        var tempi: Data? = nil
        /// The lines and the system WAV given to the engine: the voice prints come from these.
        let battute: [Battuta]
        let wavSistema: URL?
    }

    private nonisolated static func elabora(_ riunione: Riunione, microfono: URL?, sistema: URL?, temporanea: URL,
                                            motore: any MotoreRiunioni, separatore: any SeparatoreVoce,
                                            espandi: Conversione, dizionario: Dizionario) async -> Result<Prodotto, ErroreGiro> {
        guard microfono != nil || sistema != nil else { return .failure(.audioMancante) }
        do {
            try FileManager.default.createDirectory(at: temporanea, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            return .failure(.nonRiuscita)
        }

        var altri: [Parola] = []
        var turni: [Turno]?
        var senzaTurni = false
        var wavSistema: URL?
        if let sistema {
            guard let wav = await comeWAV(sistema, traccia: .sistema, in: temporanea, espandi: espandi) else {
                return .failure(.nonRiuscita)
            }
            wavSistema = wav
            do {
                altri = try await motore.parole(wav)
            } catch {
                return .failure(.delMotore(error))
            }
            // If the volume can't be read, all words are kept.
            if let livelli = try? LivelloParole.picchi(altri, audio: wav) {
                altri = ComponiRiunione.senzaSottofondo(altri, livelli: livelli)
            }
            do {
                turni = try await motore.turni(wav)
            } catch {
                turni = nil
                senzaTurni = true
            }
        }

        var tu: [Parola] = []
        if let microfono {
            guard let wav = await comeWAV(microfono, traccia: .microfono, in: temporanea, espandi: espandi) else {
                return .failure(.nonRiuscita)
            }
            var daTrascrivere = wav
            if let wavSistema {
                let separato = temporanea.appendingPathComponent("microfono-separato.wav")
                // If separation fails, use the whole microphone: losing the recording user's voice is worse than duplicates.
                if (try? await separatore.separa(microfono: wav, sistema: wavSistema, uscita: separato)) != nil {
                    daTrascrivere = separato
                }
            }
            do {
                tu = try await motore.parole(daTrascrivere)
            } catch {
                return .failure(.delMotore(error))
            }
        }

        let paroleTu = tu, paroleAltri = altri, turniFinali = turni
        let (markdown, tempi, battute) = await Task.detached(priority: .utility) {
            let battute = ComponiRiunione.battute(tu: paroleTu, altri: paroleAltri, turni: turniFinali)
            return (ComponiRiunione.markdown(riunione, battute: battute, dizionario: dizionario),
                    try? JSONEncoder().encode(battute.map(TempiBattuta.init)), battute)
        }.value
        return .success(Prodotto(markdown: markdown, senzaTurni: senzaTurni, tempi: tempi, battute: battute, wavSistema: wavSistema))
    }

    /// The WAV to give the engine: the stored one, or the m4a expanded into the temporary folder. Nil if expansion fails.
    private nonisolated static func comeWAV(_ url: URL, traccia: Traccia, in temporanea: URL, espandi: Conversione) async -> URL? {
        guard url.pathExtension.lowercased() == "m4a" else { return url }
        let uscita = temporanea.appendingPathComponent("\(traccia.rawValue).wav")
        do {
            try await espandi(url, uscita)
            return uscita
        } catch {
            return nil
        }
    }

    // MARK: text files

    private struct Registro: Codable {
        let testo: String
        let modificato: Date
    }

    private struct Scritto: Sendable {
        let url: URL
        /// False if it rewrote the file of a previous transcription.
        let nuovo: Bool
    }

    private nonisolated static func nomeSicuro(_ nome: String) -> String {
        let pulito = nome.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return pulito.isEmpty ? "Riunione" : pulito
    }

    /// Writes the Markdown atomically with 0600 permissions. Nil if the folder isn't writable.
    private nonisolated static func scriviTesto(_ markdown: String, cartella: URL, nome: String, precedente: String?,
                                                registro: URL) -> Scritto? {
        let fm = FileManager.default
        let provvisorio = cartella.appendingPathComponent(".\(UUID().uuidString).voce-provvisorio")
        do {
            try fm.createDirectory(at: cartella, withIntermediateDirectories: true)
            guard fm.createFile(atPath: provvisorio.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
        } catch {
            return nil
        }
        // After `link` it removes the extra name, after `rename` it finds nothing: either way it doesn't stay.
        defer { unlink(provvisorio.path) }
        do {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: provvisorio.path)
            let handle = try FileHandle(forWritingTo: provvisorio)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data(markdown.utf8))
            try handle.synchronize()
        } catch {
            return nil
        }

        let scritto: Scritto
        if let vecchio = riscrivibile(precedente, cartella: cartella, registro: registro) {
            guard rename(provvisorio.path, vecchio.path) == 0 else { return nil }
            scritto = Scritto(url: vecchio, nuovo: false)
        } else {
            guard let url = collegaNuovo(provvisorio, cartella: cartella, nome: nome) else { return nil }
            scritto = Scritto(url: url, nuovo: true)
        }
        registra(scritto.url, in: registro)
        return scritto
    }

    /// Rewrites the title in the text and gives it the new name, in its folder. Nil if the file is missing or can't be written:
    /// in that case it stays as it was.
    private nonisolated static func rinominaTesto(_ percorso: String, nome: String, riunione: Riunione,
                                                  personePrima: [String: String]?, registro: URL) -> URL? {
        let fm = FileManager.default
        let vecchio = URL(fileURLWithPath: percorso)
        let cartella = vecchio.deletingLastPathComponent()
        guard let attributi = try? fm.attributesOfItem(atPath: vecchio.path),
              (attributi[.type] as? FileAttributeType) == .typeRegular,
              let dati = try? Data(contentsOf: vecchio), let testo = String(data: dati, encoding: .utf8) else { return nil }
        // If nobody touched it after transcription, it stays rewritable under the new name too.
        let intatto = riscrivibile(percorso, cartella: cartella, registro: registro) != nil

        let provvisorio = cartella.appendingPathComponent(".\(UUID().uuidString).voce-provvisorio")
        guard fm.createFile(atPath: provvisorio.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
        defer { unlink(provvisorio.path) }
        do {
            let handle = try FileHandle(forWritingTo: provvisorio)
            defer { try? handle.close() }
            let nuovo = ComponiRiunione.conPersone(ComponiRiunione.conTitolo(testo, riunione), da: personePrima, a: riunione.persone)
            try handle.write(contentsOf: Data(nuovo.utf8))
            try handle.synchronize()
        } catch {
            return nil
        }

        let nuovo: URL
        if vecchio.lastPathComponent == "\(nome).md" {
            guard rename(provvisorio.path, vecchio.path) == 0 else { return nil }
            nuovo = vecchio
        } else {
            guard let url = collegaNuovo(provvisorio, cartella: cartella, nome: nome) else { return nil }
            try? fm.removeItem(at: vecchio)
            nuovo = url
        }
        if intatto { registra(nuovo, in: registro) }
        return nuovo
    }

    /// Rewrites the file with the corrected line, atomically. True also when there was nothing to change.
    private nonisolated static func correggiTesto(_ percorso: String, riga: Int, testo: String?, chi: String?, registro: URL) -> Bool {
        let fm = FileManager.default
        let file = URL(fileURLWithPath: percorso)
        guard let attributi = try? fm.attributesOfItem(atPath: file.path),
              (attributi[.type] as? FileAttributeType) == .typeRegular,
              let dati = try? Data(contentsOf: file), let prima = String(data: dati, encoding: .utf8) else { return false }
        guard let dopo = TestoRiunione.corretto(prima, riga: riga, testo: testo, chi: chi) else { return true }
        let provvisorio = file.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).voce-provvisorio")
        guard fm.createFile(atPath: provvisorio.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return false }
        defer { unlink(provvisorio.path) }
        do {
            let handle = try FileHandle(forWritingTo: provvisorio)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data(dopo.utf8))
            try handle.synchronize()
        } catch {
            return false
        }
        guard rename(provvisorio.path, file.path) == 0 else { return false }
        // Without the record the file is no longer "the one written by transcription": nobody overwrites it.
        try? fm.removeItem(at: registro)
        return true
    }

    /// First free name among `name.md`, `name 2.md`, `name 3.md`…: `link` fails if it exists, so it never overwrites.
    private nonisolated static func collegaNuovo(_ provvisorio: URL, cartella: URL, nome: String) -> URL? {
        let fm = FileManager.default
        for n in 1...10_000 {
            let destinazione = cartella.appendingPathComponent(n == 1 ? "\(nome).md" : "\(nome) \(n).md")
            if link(provvisorio.path, destinazione.path) == 0 { return destinazione }
            let codice = errno
            if codice == EEXIST { continue }
            // Volume without hard links: check, then rename.
            if (try? fm.attributesOfItem(atPath: destinazione.path)) != nil { continue }
            return rename(provvisorio.path, destinazione.path) == 0 ? destinazione : nil
        }
        return nil
    }

    /// The previous transcription's file, if still in the current folder and nobody has modified it since.
    private nonisolated static func riscrivibile(_ precedente: String?, cartella: URL, registro: URL) -> URL? {
        guard let precedente else { return nil }
        let url = URL(fileURLWithPath: precedente)
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().path == cartella.resolvingSymlinksInPath().path,
              let attributi = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributi[.type] as? FileAttributeType) == .typeRegular,
              let modificato = attributi[.modificationDate] as? Date,
              let dati = try? Data(contentsOf: registro),
              let voce = try? JSONDecoder().decode(Registro.self, from: dati),
              voce.testo == precedente,
              modificato.timeIntervalSince(voce.modificato) <= tolleranzaModifica else { return nil }
        return url
    }

    /// Records next to the meeting when the text was written, to recognize manual edits.
    private nonisolated static func registra(_ testo: URL, in registro: URL) {
        let fm = FileManager.default
        guard let attributi = try? fm.attributesOfItem(atPath: testo.path),
              let modificato = attributi[.modificationDate] as? Date,
              let dati = try? JSONEncoder().encode(Registro(testo: testo.path, modificato: modificato)),
              (try? dati.write(to: registro, options: .atomic)) != nil else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: registro.path)
    }
}

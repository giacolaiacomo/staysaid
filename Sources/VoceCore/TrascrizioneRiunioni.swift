import Foundation
import Observation

/// Trascrive le riunioni finite, una alla volta, in sottofondo.
@MainActor @Observable
public final class TrascrizioneRiunioni {
    /// Riunione in lavorazione, se c'e'.
    public private(set) var inCorso: UUID?
    /// Chiamata a ogni cambio nell'archivio, per aggiornare l'elenco.
    @ObservationIgnored public var suCambio: (() -> Void)?
    /// Avvisi brevi: testo e se e' un errore.
    @ObservationIgnored public var suAvviso: ((String, Bool) -> Void)?
    /// Il testo di una riunione e' stato scritto.
    @ObservationIgnored public var suTrascritta: ((UUID) -> Void)?

    /// Da un file audio a un altro: compressione WAV→m4a ed espansione m4a→WAV.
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
    /// `controlla()` chiesto: la scansione la fa il lavoro tra una riunione e l'altra, cosi' non vede mai uno stato vecchio.
    @ObservationIgnored private var daControllare = false
    @ObservationIgnored private var lavoro: Task<Void, Never>?
    /// Riunione il cui testo sta ancora per essere scritto. Dopo il salvataggio `inCorso` resta per le voci e la compressione,
    /// ma il testo c'e' gia': nomi e correzioni vanno nel file, non ad aspettare un salvataggio che non arriva piu'.
    @ObservationIgnored private var testoInArrivo: UUID?

    nonisolated static let durataMinima: TimeInterval = 3
    /// Oltre questo scarto la data di modifica del testo vuol dire che qualcuno l'ha toccato.
    nonisolated static let tolleranzaModifica: TimeInterval = 2
    nonisolated static let nomeRegistro = "trascrizione.json"

    /// `cartellaTesti` si legge a ogni riunione: l'utente puo' cambiarla.
    public convenience init(archivio: ArchivioRiunioni, motore: any MotoreRiunioni, separatore: any SeparatoreVoce,
                            dizionario: @escaping @Sendable () async -> Dizionario, cartellaTesti: @escaping @MainActor () -> URL) {
        self.init(archivio: archivio, motore: motore, separatore: separatore, dizionario: dizionario, cartellaTesti: cartellaTesti,
                  comprimi: { try await AudioCompresso.comprimi($0, in: $1) },
                  espandi: { try await AudioCompresso.espandi($0, in: $1) },
                  cartellaTemporanea: FileManager.default.temporaryDirectory)
    }

    /// Compressione, espansione e cartella temporanea sono sostituibili perche' i test non devono usare AAC.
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

    /// Mette in fila tutte le riunioni finite e non ancora trascritte. Da chiamare all'avvio e quando una riunione si chiude.
    public func controlla() {
        daControllare = true
        avviaLavoro()
    }

    /// Trascrive di nuovo una riunione, anche gia' fatta o fallita.
    public func riprova(_ id: UUID) {
        guard id != inCorso, !fila.contains(where: { $0.id == id }) else { return }
        fila.append(InFila(id: id, forzata: true))
        avviaLavoro()
    }

    /// Aspetta che il lavoro sia finito, compreso quello chiesto nel frattempo.
    func attendi() async {
        while let l = lavoro { await l.value }
    }

    // MARK: fila

    private func avviaLavoro() {
        guard lavoro == nil else { return }
        lavoro = Task { await self.gira() }
    }

    private func gira() async {
        // Tiene l'app sveglia mentre lavora senza impedire il sonno del Mac.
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

    // MARK: una riunione

    private func trascrivi(_ voce: InFila) async {
        let id = voce.id
        guard let riunione = await cerca(id), riunione.stato != .inCorso,
              voce.forzata || Self.daTrascrivere(riunione) else { return }
        do {
            try await archivio.aggiorna(id, trascrizione: .inCorso)
        } catch {
            return
        }
        // Le impronte che si stanno recuperando per questa riunione nascono dal testo vecchio: non si scrivono.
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
        // Eliminata durante il lavoro: niente testo e niente avvisi.
        // Si rilegge: il nome puo' essere arrivato mentre si trascriveva.
        guard let attuale = await cerca(id) else { return }
        let cartella = cartellaTesti()
        let registro = await archivio.cartella(per: id).appendingPathComponent(Self.nomeRegistro)
        let nome = Self.nomeSicuro(ComponiRiunione.nomeFile(attuale))
        let precedente = attuale.testo
        // Anche i nomi delle persone possono essere arrivati nel frattempo.
        let markdown = ComponiRiunione.conPersone(ComponiRiunione.conTitolo(prodotto.markdown, attuale),
                                                  da: riunione.persone, a: attuale.persone)
        let scritto = await Task.detached(priority: .utility) {
            TrascrizioneRiunioni.scriviTesto(markdown, cartella: cartella, nome: nome, precedente: precedente, registro: registro)
        }.value
        guard let scritto else {
            await fallisci(id, ErroreGiro.scrittura.messaggio)
            return
        }
        // I tempi delle parole stanno accanto all'audio: senza, il lettore segue solo l'inizio delle battute.
        let fileTempi = registro.deletingLastPathComponent().appendingPathComponent(TempiBattuta.nomeFile)
        if let tempi = prodotto.tempi { try? tempi.write(to: fileTempi, options: .atomic) } else { try? FileManager.default.removeItem(at: fileTempi) }

        do {
            try await archivio.aggiorna(id, trascrizione: .fatta, testo: scritto.url.path)
        } catch {
            guard await cerca(id) != nil else {
                if scritto.nuovo { try? FileManager.default.removeItem(at: scritto.url) }
                return
            }
            // Il testo c'e' ma lo stato non si e' salvato: l'audio resta com'e', la prossima volta si riprova.
            suCambio?()
            avviso("Trascrizione pronta", errore: false)
            return
        }
        testoInArrivo = nil
        suCambio?()
        avviso("Trascrizione pronta", errore: false)
        suTrascritta?(id)
        if prodotto.senzaTurni { avviso("Trascritta senza distinguere le persone", errore: false) }
        // Prima della compressione: serve il WAV.
        await salvaVoci(id, prodotto)
        await comprimiTracce(id)
    }

    // MARK: voci tra riunioni

    /// Chi calcola le impronte, chiesto a ogni riunione: nil se la funzione e' spenta o il modello manca.
    @ObservationIgnored public var calcolatoreImpronte: (@MainActor () -> (any CalcolatoreImpronte)?)?

    /// Cresce a ogni `cancellaVoci()`: un calcolo cominciato prima non deve riscrivere cio' che l'utente ha tolto.
    @ObservationIgnored private var cancellazioni = 0
    @ObservationIgnored private var recupero: Task<Void, Never>?
    /// `recuperaVoci()` chiesto: se arriva mentre si recupera, si fa un altro giro.
    @ObservationIgnored private var daRecuperare = false
    /// Riunione di cui si recuperano le impronte; torna nil se intanto la si trascrive di nuovo.
    @ObservationIgnored private var inRecupero: UUID?

    /// Le proposte «Persona N sembra Sara» per una riunione trascritta. Vuoto se non ha impronte.
    public func proposteVoci(per id: UUID) async -> [PropostaVoce] {
        guard calcolatoreImpronte?() != nil else { return [] }
        let tutte = await archivio.riunioni()
        guard let riunione = tutte.first(where: { $0.id == id }) else { return [] }
        let cartella = await archivio.cartella(per: id)
        var altre: [(riunione: Riunione, cartella: URL)] = []
        for r in tutte where r.id != id { altre.append((r, await archivio.cartella(per: r.id))) }
        return await Self.proposte(per: riunione, in: cartella, altre: altre)
    }

    /// L'utente ha detto si': tutte le battute di quella persona prendono il nome.
    public func confermaVoce(_ id: UUID, numero: Int, nome: String) async {
        await rinominaPersona(id, numero: numero, nome: nome)
    }

    /// L'utente ha detto no: quella proposta non torna piu' per quella persona in quella riunione.
    public func rifiutaVoce(_ id: UUID, numero: Int, nome: String) async {
        await Self.aggiungiRifiuto(numero: numero, nome: nome, in: await archivio.cartella(per: id))
        suCambio?()
    }

    /// Tutte le proposte in attesa, dalla riunione piu' recente: per confermarle da un posto solo.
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

    /// Le voci con un nome e un'impronta, in ordine alfabetico: quelle che l'app puo' proporre.
    public func vociConosciute() async -> [VoceConosciuta] {
        var coppie: [(riunione: Riunione, cartella: URL)] = []
        for r in await archivio.riunioni() { coppie.append((r, await archivio.cartella(per: r.id))) }
        return await Self.conosciute(coppie)
    }

    /// Toglie le impronte legate a un nome, in tutte le riunioni. Il nome resta scritto nei testi.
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
            // Il file resta, anche vuoto: il recupero non ricalcola quello che l'utente ha tolto.
            try? voci.scrivi(in: cartella)
        }
    }

    /// Toglie le impronte di tutte le riunioni. I nomi gia' scritti restano.
    public func cancellaVoci() async {
        cancellazioni += 1
        daRecuperare = false
        for r in await archivio.riunioni() {
            let cartella = await archivio.cartella(per: r.id)
            await Self.cancellaFileVoci(in: cartella)
            // Un file senza impronte al posto di quello tolto: il recupero salta la riunione e le voci cancellate
            // non tornano da sole. Tornano solo con una nuova trascrizione.
            if r.trascrizione == .fatta { await Self.segnaSenzaVoci(in: cartella) }
        }
        suCambio?()
    }

    /// Calcola in sottofondo le impronte delle riunioni gia' trascritte che non le hanno, una alla volta, dopo le trascrizioni in fila.
    public func recuperaVoci() {
        daRecuperare = true
        guard recupero == nil else { return }
        recupero = Task(priority: .utility) { await self.giraRecupero() }
    }

    /// Aspetta che il recupero delle voci sia finito.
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

    /// Falso se il recupero si deve fermare: funzione spenta o impronte cancellate.
    private func recupera(_ id: UUID, cancellazioni prima: Int) async -> Bool {
        let cartella = await archivio.cartella(per: id)
        guard await Self.leggiVoci(in: cartella) == nil else { return true }
        // Mai insieme a una trascrizione: `lavoro` c'e' finche' una e' in corso o in fila.
        while lavoro != nil { try? await Task.sleep(for: .seconds(2)) }
        guard cancellazioni == prima, let calcolatore = calcolatoreImpronte?() else { return false }
        inRecupero = id
        defer { inRecupero = nil }
        // Durante l'attesa puo' essere stata eliminata, o trascritta di nuovo con le sue impronte.
        guard let riunione = await cerca(id), riunione.trascrizione == .fatta, let testo = riunione.testo,
              await Self.leggiVoci(in: cartella) == nil else { return true }

        let valide = { @MainActor in self.inRecupero == id && self.vociAncoraVolute(dopo: prima) }
        guard let audio = await archivio.audio(per: id, traccia: .sistema),
              let tratti = await Self.trattiSalvati(testo: testo, cartella: cartella, persone: riunione.persone ?? [:]),
              !tratti.isEmpty else {
            // Un file vuoto, per non riprovarci a ogni avvio.
            await scriviVoci(VociRiunione(modello: ImpronteCoreML.nomeModello), in: cartella, se: valide)
            return true
        }
        let temporanea = cartellaTemporanea.appendingPathComponent("voce-impronte-\(UUID().uuidString)", isDirectory: true)
        // Se il calcolo non riesce non si scrive niente: ci si riprova la prossima volta.
        if let impronte = await Self.impronte(audio, tratti: tratti, calcolatore: calcolatore, temporanea: temporanea, espandi: espandi) {
            await scriviVoci(Self.voci(impronte), in: cartella, se: valide)
            suCambio?()
        }
        return true
    }

    /// Le impronte di una riunione appena trascritta. Qualunque errore si ignora: la trascrizione e' gia' riuscita.
    private nonisolated static func segnaSenzaVoci(in cartella: URL) async {
        try? VociRiunione(modello: ImpronteCoreML.nomeModello).scrivi(in: cartella)
    }

    private func salvaVoci(_ id: UUID, _ prodotto: Prodotto) async {
        let prima = cancellazioni
        let cartella = await archivio.cartella(per: id)
        // Le impronte di prima valgono per i numeri di prima: via subito, anche a funzione spenta e anche se il calcolo
        // fallisce. Altrimenti un nome resterebbe legato alla voce sbagliata.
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

    /// Scrive le impronte se valgono ancora. Si ricontrolla anche dopo: la cancellazione puo' arrivare durante la scrittura.
    private func scriviVoci(_ voci: VociRiunione, in cartella: URL, se valide: @MainActor () -> Bool) async {
        guard valide() else { return }
        await Self.scriviFileVoci(voci, in: cartella)
        if !valide() { await Self.cancellaFileVoci(in: cartella) }
    }

    // MARK: file delle voci, fuori dal main

    /// Una modifica alla volta: un «no» legge e riscrive il file, e non deve perdere quello di un attimo prima ne' rifare un file cancellato.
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

    /// I tratti di una riunione gia' trascritta. Nil se il testo o i tempi mancano, o non combaciano.
    private nonisolated static func trattiSalvati(testo: String, cartella: URL, persone: [String: String]) async -> [Int: [TrattoVoce]]? {
        guard let markdown = try? String(contentsOf: URL(fileURLWithPath: testo), encoding: .utf8) else { return nil }
        if let dati = try? Data(contentsOf: cartella.appendingPathComponent(TempiBattuta.nomeFile)),
           let tempi = try? JSONDecoder().decode([TempiBattuta].self, from: dati),
           let precisi = ConfrontoVoci.tratti(markdown: markdown, tempi: tempi, persone: persone) {
            return precisi
        }
        // Riunioni trascritte prima dei tempi parola per parola, o con il testo corretto a mano: bastano gli inizi delle battute.
        return ConfrontoVoci.tratti(markdown: markdown, persone: persone)
    }

    /// Nil se l'audio non si espande o il calcolo non riesce.
    private nonisolated static func impronte(_ audio: URL, tratti: [Int: [TrattoVoce]], calcolatore: any CalcolatoreImpronte,
                                             temporanea: URL, espandi: Conversione) async -> [Int: [Float]]? {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: temporanea) }
        guard (try? fm.createDirectory(at: temporanea, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              let wav = await comeWAV(audio, traccia: .sistema, in: temporanea, espandi: espandi) else { return nil }
        return try? await calcolatore.impronte(wav: wav, tratti: tratti)
    }

    // MARK: nome

    /// Da' un nome alla riunione; vuoto lo toglie. Se il testo c'e' gia', il file prende il nome nuovo e il titolo dentro cambia.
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

    /// Porta nel file gia' scritto il nome e le persone che la riunione ha adesso.
    /// Mentre si trascrive il file non c'e' ancora, o sta per essere riscritto: li prende al salvataggio.
    private func aggiornaTesto(_ id: UUID, personePrima: [String: String]?) async {
        guard testoInArrivo != id, let attuale = await cerca(id), attuale.trascrizione == .fatta, let percorso = attuale.testo else { return }
        let registro = await archivio.cartella(per: id).appendingPathComponent(Self.nomeRegistro)
        let nomeFile = Self.nomeSicuro(ComponiRiunione.nomeFile(attuale))
        let nuovo = await Task.detached(priority: .userInitiated) {
            TrascrizioneRiunioni.rinominaTesto(percorso, nome: nomeFile, riunione: attuale, personePrima: personePrima,
                                               registro: registro)
        }.value
        if let nuovo, nuovo.path != percorso { try? await archivio.spostaTesto(id, testo: nuovo.path) }
    }

    // MARK: esiti

    /// Applica cio' che un altro programma ha ricavato dal testo: i nomi delle persone, e il titolo se la riunione non ha un nome.
    /// Restituisce falso se l'esito non riguarda nessuna riunione o e' gia' stato applicato.
    @discardableResult
    public func applica(_ esito: EsitoRiunione) async -> Bool {
        guard let riunione = await archivio.riunioni().first(where: { $0.codice == esito.riunione.lowercased() }),
              esito.versione > (riunione.versioneEsito ?? 0) else { return false }
        let id = riunione.id
        do {
            try await archivio.registraEsito(id, persone: esito.personePulite, versione: esito.versione)
            // Un nome dato dalla persona o dal calendario non si tocca.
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

    /// Il nome dato a mano a una persona della riunione: vale per tutte le sue battute, nel file e nell'archivio.
    /// La versione dell'esito non cambia: un riconoscimento che arriva dopo da fuori puo' ancora correggerlo.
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

    /// Corregge una battuta nel file: il testo, chi parla, o tutti e due. Da li' il file conta come toccato a mano:
    /// una nuova trascrizione ne scrive un altro e le correzioni restano. Falso se il file non si e' potuto scrivere.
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

    /// Legge e applica gli esiti lasciati in `cartella`, un file JSON per riunione, e li toglie.
    /// Un file che non si legge si toglie lo stesso: chi l'ha scritto lo riscrive intero, con file temporaneo e rename.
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
            // Sparita durante il lavoro: si scarta in silenzio.
            guard await cerca(id) != nil else { return }
        }
        suCambio?()
        avviso(messaggio, errore: true)
    }

    /// Solo a testo salvato: i WAV della cartella della riunione diventano m4a. Se non riesce il WAV resta, senza avviso.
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

    // MARK: lavoro fuori dal main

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
        /// I tempi delle parole, battuta per battuta, gia' pronti per il disco.
        var tempi: Data? = nil
        /// Le battute e il WAV di sistema dato al motore: da qui le impronte delle voci.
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
            // Se il volume non si legge le parole restano tutte.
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
                // Se la separazione non riesce si usa il microfono intero: perdere la voce di chi registra e' peggio dei doppioni.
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

    /// Il WAV da dare al motore: quello dell'archivio, o l'm4a espanso nella cartella temporanea. Nil se l'espansione fallisce.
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

    // MARK: file di testo

    private struct Registro: Codable {
        let testo: String
        let modificato: Date
    }

    private struct Scritto: Sendable {
        let url: URL
        /// Falso se ha riscritto il file di una trascrizione precedente.
        let nuovo: Bool
    }

    private nonisolated static func nomeSicuro(_ nome: String) -> String {
        let pulito = nome.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return pulito.isEmpty ? "Riunione" : pulito
    }

    /// Scrive il Markdown in modo atomico con permessi 0600. Nil se la cartella non e' scrivibile.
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
        // Dopo `link` toglie il nome in piu', dopo `rename` non trova niente: in ogni caso non resta.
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

    /// Riscrive il titolo nel testo e gli da' il nome nuovo, nella cartella dove sta. Nil se il file non c'e' o non si scrive:
    /// in quel caso resta com'era.
    private nonisolated static func rinominaTesto(_ percorso: String, nome: String, riunione: Riunione,
                                                  personePrima: [String: String]?, registro: URL) -> URL? {
        let fm = FileManager.default
        let vecchio = URL(fileURLWithPath: percorso)
        let cartella = vecchio.deletingLastPathComponent()
        guard let attributi = try? fm.attributesOfItem(atPath: vecchio.path),
              (attributi[.type] as? FileAttributeType) == .typeRegular,
              let dati = try? Data(contentsOf: vecchio), let testo = String(data: dati, encoding: .utf8) else { return nil }
        // Se nessuno l'ha toccato dopo la trascrizione resta riscrivibile anche col nome nuovo.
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

    /// Riscrive il file con la battuta corretta, in modo atomico. Vero anche quando non c'era niente da cambiare.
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
        // Senza il registro il file non e' piu' «quello scritto dalla trascrizione»: nessuno ci passa sopra.
        try? fm.removeItem(at: registro)
        return true
    }

    /// Primo nome libero tra `nome.md`, `nome 2.md`, `nome 3.md`…: `link` fallisce se il nome esiste, quindi non sovrascrive mai.
    private nonisolated static func collegaNuovo(_ provvisorio: URL, cartella: URL, nome: String) -> URL? {
        let fm = FileManager.default
        for n in 1...10_000 {
            let destinazione = cartella.appendingPathComponent(n == 1 ? "\(nome).md" : "\(nome) \(n).md")
            if link(provvisorio.path, destinazione.path) == 0 { return destinazione }
            let codice = errno
            if codice == EEXIST { continue }
            // Volume senza link fisici: controllo e poi rinomina.
            if (try? fm.attributesOfItem(atPath: destinazione.path)) != nil { continue }
            return rename(provvisorio.path, destinazione.path) == 0 ? destinazione : nil
        }
        return nil
    }

    /// Il file della trascrizione precedente, se e' ancora nella cartella attuale e nessuno l'ha modificato dopo.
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

    /// Ricorda accanto alla riunione quando il testo e' stato scritto, per riconoscere le modifiche a mano.
    private nonisolated static func registra(_ testo: URL, in registro: URL) {
        let fm = FileManager.default
        guard let attributi = try? fm.attributesOfItem(atPath: testo.path),
              let modificato = attributi[.modificationDate] as? Date,
              let dati = try? JSONEncoder().encode(Registro(testo: testo.path, modificato: modificato)),
              (try? dati.write(to: registro, options: .atomic)) != nil else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: registro.path)
    }
}

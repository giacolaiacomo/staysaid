import Foundation
import Observation

/// Tiene il giro di una riunione: chiede, registra le due tracce, chiude.
/// I comandi (eventi delle chiamate, risposte, avvio e fermo) si elaborano uno alla volta nell'ordine di arrivo;
/// gli eventi delle tracce arrivano in una fila a parte e diventano solo avvisi.
@MainActor @Observable
public final class CoordinatoreRiunioni {
    public private(set) var stato: StatoRiunioni = .nessuna
    public private(set) var riunioni: [Riunione] = []
    public private(set) var spazio: Int64 = 0
    /// Nil finche' non si riesce a leggere dalla chiamata. In muto la voce di chi registra non si scrive.
    public private(set) var inMuto: Bool?
    /// La chiamata risulta in muto ma il microfono sente parlare: forse il muto e' letto male. Chi registra decide.
    public private(set) var sospettoMuto = false
    @ObservationIgnored private var sospetto = SospettoMuto()
    /// Scelta di chi registra per questa riunione: il muto letto dalla chiamata non conta piu'.
    @ObservationIgnored private var mutoIgnorato = false
    /// La registrazione in corso e' in pausa: le tracce scrivono silenzio.
    public private(set) var inPausa = false
    /// Pausa e volume delle tracce, condivisi con i registratori.
    @ObservationIgnored public let controllo: ControlloTracce
    /// Avvisi brevi per l'indicatore: testo e se e' un errore.
    @ObservationIgnored public var suAvviso: ((String, Bool) -> Void)?
    /// Una riunione e' stata chiusa e salvata.
    @ObservationIgnored public var suSalvata: (() -> Void)?

    @ObservationIgnored private let microfono: any RegistratoreTraccia
    @ObservationIgnored private let sistema: any RegistratoreTraccia
    @ObservationIgnored private let archivio: ArchivioRiunioni
    @ObservationIgnored private let segnali: AsyncStream<Segnale>.Continuation

    private enum Comando: Sendable { case chiamata(EventoChiamata), risposta(Bool), rispostaFine(Bool), aMano, ferma, scarta, pausa, riprendi, segna }
    private struct Segnale: Sendable {
        let sessione: Int
        let traccia: Traccia
        let evento: EventoTraccia
    }

    @ObservationIgnored private var coda: Task<Void, Never>?
    /// La riunione dalla creazione nell'archivio fino alla chiusura dei file.
    @ObservationIgnored private var corrente: Riunione?
    /// La chiamata che si sta registrando; nil se avviata a mano.
    @ObservationIgnored private var chiamataCorrente: Chiamata?
    /// Istante zero delle tracce della riunione in corso.
    @ObservationIgnored private var origineCorrente: OrigineTempo?
    /// Secondi dall'inizio in cui e' cominciata la pausa in corso.
    @ObservationIgnored private var inizioPausa: TimeInterval?
    /// Chiamate aperte a cui la domanda e' gia' stata fatta: non si richiede finche' non finiscono.
    @ObservationIgnored private var chieste: Set<String> = []
    /// Chiamate arrivate mentre si era occupati, ancora aperte e mai chieste.
    @ObservationIgnored private var inSospeso: [Chiamata] = []
    @ObservationIgnored private var sessioni = 0
    /// Sessione delle tracce in corso: gli eventi di altre sessioni si ignorano.
    @ObservationIgnored private var sessioneAttiva: Int?
    @ObservationIgnored private var tracceAttive: Set<Traccia> = []
    @ObservationIgnored private var attivita: (any NSObjectProtocol)?
    @ObservationIgnored private var sorveglianza: Task<Void, Never>?

    /// Riprova la traccia che non e' partita; restituisce se alla fine e' partita.
    @ObservationIgnored private var recupero: (traccia: Traccia, lavoro: Task<Bool, Never>)?
    @ObservationIgnored private let attesaRecupero: Duration
    @ObservationIgnored private let lettoreMuto: (any LettoreMuto)?
    @ObservationIgnored private var calcoloOnda: Task<OndaRiunione?, Never>?
    @ObservationIgnored private let interruttore: InterruttoreMuto
    @ObservationIgnored private let attesaMuto: Duration
    @ObservationIgnored private var ascoltoMuto: Task<Void, Never>?

    static let liberoPerAvviare: Int64 = 2_000_000_000
    static let liberoMinimo: Int64 = 500_000_000
    static let durataMinima: TimeInterval = 3
    static let intervalloSpazio: Duration = .seconds(60)
    static let intervalloMuto: Duration = .milliseconds(200)

    public init(microfono: any RegistratoreTraccia, sistema: any RegistratoreTraccia, archivio: ArchivioRiunioni,
                attesaRecupero: Duration = .seconds(5), lettoreMuto: (any LettoreMuto)? = nil,
                interruttore: InterruttoreMuto = InterruttoreMuto(), attesaMuto: Duration = .seconds(20),
                controllo: ControlloTracce = ControlloTracce()) {
        self.controllo = controllo
        self.lettoreMuto = lettoreMuto
        self.interruttore = interruttore
        self.attesaMuto = attesaMuto
        self.attesaRecupero = attesaRecupero
        self.microfono = microfono
        self.sistema = sistema
        self.archivio = archivio
        let (flusso, segnali) = AsyncStream.makeStream(of: Segnale.self)
        self.segnali = segnali
        // Una fila sola per gli eventi di tutte le tracce: l'ordine di arrivo si mantiene.
        Task { [weak self] in
            for await segnale in flusso { self?.gestisci(segnale) }
        }
        Task { await self.ricarica() }
    }

    deinit { segnali.finish() }

    // MARK: comandi

    public func ricevi(_ evento: EventoChiamata) { accoda(.chiamata(evento)) }
    /// Risposta a `chiede`.
    public func rispondi(registra: Bool) { accoda(.risposta(registra)) }
    /// Risposta a `chiedeFine`.
    public func rispondiFine(ferma: Bool) { accoda(.rispostaFine(ferma)) }
    /// Avvio a mano dal menu, senza chiamata rilevata.
    public func avviaAMano() { accoda(.aMano) }
    public func ferma() { accoda(.ferma) }
    /// Ferma e butta la registrazione in corso: la cartella va nel Cestino, niente trascrizione.
    public func scarta() { accoda(.scarta) }
    public func pausa() { accoda(.pausa) }
    public func riprendi() { accoda(.riprendi) }
    /// Segna il momento attuale: nel testo compare una riga all'ora giusta.
    public func segna() { accoda(.segna) }

    /// Ferma e aspetta che i file siano chiusi: per l'uscita dall'app.
    public func fermaEAttendi() async {
        await accoda(.ferma).value
    }

    public func elimina(_ id: UUID) async {
        guard id != corrente?.id else { return }
        try? await archivio.elimina(id)
        await ricarica()
    }

    public func cartella(per id: UUID) async -> URL { await archivio.cartella(per: id) }

    /// I file audio che ci sono, per il riascolto: la tua voce e quella degli altri, allineate dal secondo zero.
    public func audio(per id: UUID) async -> [URL] {
        var file: [URL] = []
        for traccia in [Traccia.microfono, .sistema] {
            if let url = await archivio.audio(per: id, traccia: traccia) { file.append(url) }
        }
        return file
    }

    /// I tempi delle parole di una riunione trascritta. Vuoto per le riunioni trascritte prima che si salvassero.
    public func tempi(per id: UUID) async -> [TempiBattuta] {
        let file = await archivio.cartella(per: id).appendingPathComponent(TempiBattuta.nomeFile)
        guard let dati = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([TempiBattuta].self, from: dati)) ?? []
    }

    /// La forma d'onda di una riunione. La prima volta si calcola dall'audio (qualche secondo), poi si legge dal disco.
    /// Una alla volta: leggere due tracce intere pesa. Nil se l'audio non c'e'.
    public func onda(per id: UUID) async -> OndaRiunione? {
        let file = await archivio.cartella(per: id).appendingPathComponent(OndaRiunione.nomeFile)
        if let dati = try? Data(contentsOf: file), let onda = try? JSONDecoder().decode(OndaRiunione.self, from: dati) { return onda }
        let tracce = await audio(per: id)
        guard !tracce.isEmpty else { return nil }
        let prima = calcoloOnda
        let lavoro = Task.detached(priority: .utility) { () -> OndaRiunione? in
            _ = await prima?.value
            var mic: [Float] = [], sis: [Float] = []
            for url in tracce {
                let volumi = (try? MiscelaRiunione.volumi(di: url)) ?? []
                if url.lastPathComponent.hasPrefix(Traccia.microfono.rawValue) { mic = volumi } else { sis = volumi }
            }
            guard !mic.isEmpty || !sis.isEmpty else { return nil }
            let onda = OndaRiunione.calcola(microfono: mic, sistema: sis)
            if let dati = try? JSONEncoder().encode(onda) { try? dati.write(to: file, options: .atomic) }
            return onda
        }
        calcoloOnda = lavoro
        return await lavoro.value
    }

    /// Porta nell'archivio una riunione registrata altrove. Poi la trascrizione la trova come le altre.
    public func importa(_ tracce: ImportaRiunione.Tracce) async throws {
        do {
            _ = try await ImportaRiunione.importa(tracce, in: archivio)
        } catch {
            await ricarica()
            throw error
        }
        await ricarica()
    }

    public func ricarica() async {
        riunioni = await archivio.riunioni()
        spazio = await archivio.spazio()
    }

    /// Aspetta che i comandi in fila siano finiti.
    func attendi() async {
        while true {
            let c = coda
            await c?.value
            if c == coda { return }
        }
    }

    @discardableResult
    private func accoda(_ comando: Comando) -> Task<Void, Never> {
        let precedente = coda
        let lavoro = Task {
            await precedente?.value
            await self.esegui(comando)
        }
        coda = lavoro
        return lavoro
    }

    private func esegui(_ comando: Comando) async {
        switch comando {
        case .chiamata(.iniziata(let c)):
            iniziata(c)
        case .chiamata(.forseFinita(let c)):
            if case .registra(let r) = stato, chiamataCorrente?.id == c.id { stato = .chiedeFine(r) }
        case .chiamata(.finita(let c)):
            await finita(c)
        case .risposta(let si):
            guard case .chiede(let c) = stato else { return }
            if si { await avvia(chiamata: c) } else { tornaANessuna() }
        case .rispostaFine(let fermare):
            guard case .chiedeFine(let r) = stato else { return }
            if fermare { await chiudi() } else { stato = .registra(r) }
        case .aMano:
            switch stato {
            case .nessuna: await avvia(chiamata: nil)
            case .chiede(let c): await avvia(chiamata: c)
            default: break
            }
        case .ferma:
            if staRegistrando { await chiudi() }
        case .scarta:
            if staRegistrando { await chiudi(scarta: true) }
        case .pausa:
            guard staRegistrando, !inPausa, let origine = origineCorrente else { return }
            inizioPausa = origine.secondi(a: mach_absolute_time())
            controllo.imposta(pausa: true)
            inPausa = true
        case .riprendi:
            guard staRegistrando, inPausa else { return }
            await chiudiPausa(a: mach_absolute_time())
        case .segna:
            guard staRegistrando, let r = corrente, let origine = origineCorrente else { return }
            let secondi = origine.secondi(a: mach_absolute_time())
            do {
                try await archivio.aggiungiSegno(r.id, secondi: secondi)
            } catch {
                avviso("Segno non salvato", errore: true)
            }
        }
    }

    private var staRegistrando: Bool {
        switch stato {
        case .registra, .chiedeFine: true
        default: false
        }
    }

    // MARK: chiamate

    private func iniziata(_ c: Chiamata) {
        guard !chieste.contains(c.id) else { return }
        if case .nessuna = stato {
            chieste.insert(c.id)
            stato = .chiede(c)
            // Trova gia' il pulsante del microfono: all'avvio la lettura e' immediata.
            if let lettoreMuto { Task { _ = await lettoreMuto.inMuto(app: c.id) } }
        } else if !inSospeso.contains(where: { $0.id == c.id }) {
            inSospeso.append(c)
        }
    }

    private func finita(_ c: Chiamata) async {
        inSospeso.removeAll { $0.id == c.id }
        switch stato {
        case .chiede(let chiesta) where chiesta.id == c.id:
            chieste.remove(c.id)
            tornaANessuna()
        case .registra, .chiedeFine:
            if chiamataCorrente?.id == c.id { await chiudi() }
        default:
            break
        }
        chieste.remove(c.id)
    }

    /// Torna a `nessuna`; se c'e' una chiamata ancora aperta e mai chiesta, la chiede subito.
    private func tornaANessuna() {
        stato = .nessuna
        if let lettoreMuto { Task { await lettoreMuto.finita() } }
        while !inSospeso.isEmpty {
            let prossima = inSospeso.removeFirst()
            guard !chieste.contains(prossima.id) else { continue }
            chieste.insert(prossima.id)
            stato = .chiede(prossima)
            return
        }
    }

    // MARK: registrazione

    private func avvia(chiamata: Chiamata?) async {
        stato = .avvio
        guard await archivio.libero() >= Self.liberoPerAvviare else {
            avviso("Poco spazio sul disco: registrazione non avviata", errore: true)
            return tornaANessuna()
        }
        let riunione: Riunione
        do {
            riunione = try await archivio.crea(app: chiamata?.nome, inizio: Date())
        } catch {
            avviso("Registrazione non riuscita", errore: true)
            return tornaANessuna()
        }
        corrente = riunione
        chiamataCorrente = chiamata
        attivita = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                         reason: "Registrazione di una riunione")
        sessioni += 1
        let sessione = sessioni
        sessioneAttiva = sessione
        tracceAttive = [.microfono, .sistema]

        // Prima delle tracce: chi entra in chiamata gia' in muto non viene registrato neanche all'inizio.
        if let lettoreMuto, let chiamata {
            segnaMuto(await lettoreMuto.inMuto(app: chiamata.id))
            ascoltaMuto(lettoreMuto, app: chiamata.id, sessione: sessione)
        }

        let fileMicrofono = await archivio.file(per: riunione.id, traccia: .microfono)
        let fileSistema = await archivio.file(per: riunione.id, traccia: .sistema)
        let origine = OrigineTempo()
        origineCorrente = origine
        inizioPausa = nil
        inPausa = false
        controllo.imposta(pausa: false)
        controllo.azzera()
        let segnali = self.segnali
        let mic = microfono, sis = sistema
        async let okMicrofono = Self.prova(mic, su: fileMicrofono, origine: origine) {
            segnali.yield(Segnale(sessione: sessione, traccia: .microfono, evento: $0))
        }
        async let okSistema = Self.prova(sis, su: fileSistema, origine: origine) {
            segnali.yield(Segnale(sessione: sessione, traccia: .sistema, evento: $0))
        }
        let (conMicrofono, conSistema) = await (okMicrofono, okSistema)

        switch (conMicrofono, conSistema) {
        case (true, true):
            break
        case (false, true):
            tracceAttive = [.sistema]
            avviso("Registro solo gli altri: microfono non disponibile", errore: true)
        case (true, false):
            tracceAttive = [.microfono]
            avviso("Registro solo te: audio di sistema non disponibile", errore: true)
        case (false, false):
            sessioneAttiva = nil
            tracceAttive = []
            _ = await fermaTracce(a: mach_absolute_time())
            lasciaMuto()
            try? await archivio.chiudi(riunione.id, durata: 0)
            try? await archivio.elimina(riunione.id)
            rilasciaAttivita()
            corrente = nil
            chiamataCorrente = nil
            origineCorrente = nil
            avviso("Registrazione non riuscita", errore: true)
            return tornaANessuna()
        }
        stato = .registra(riunione)
        sorveglia(sessione)
        if !conMicrofono { recupera(.microfono, su: fileMicrofono, origine: origine, sessione: sessione) }
        if !conSistema { recupera(.sistema, su: fileSistema, origine: origine, sessione: sessione) }
        await ricarica()
    }

    private func chiudi(scarta: Bool = false) async {
        guard let r = corrente else { return }
        stato = .chiude
        // Da qui gli eventi delle tracce di questa riunione non contano piu'.
        sessioneAttiva = nil
        tracceAttive = []
        sorveglianza?.cancel()
        sorveglianza = nil
        let host = mach_absolute_time()
        var durata = await fermaTracce(a: host)
        if let recupero {
            self.recupero = nil
            recupero.lavoro.cancel()
            // Un tentativo a meta' puo' riuscire dopo la prima `ferma`: si ferma di nuovo.
            if await recupero.lavoro.value {
                durata = max(durata, await registratore(di: recupero.traccia).ferma(a: host))
            }
        }
        // Solo a file chiusi: le ultime parole dette in muto o in pausa non devono finire sul disco.
        lasciaMuto()
        if inizioPausa != nil { await chiudiPausa(a: host) }
        controllo.azzera()
        if scarta {
            try? await archivio.chiudi(r.id, durata: durata)
            try? await archivio.elimina(r.id)
            avviso("Registrazione eliminata", errore: false)
        } else if durata < Self.durataMinima {
            // L'archivio non elimina una riunione ancora in corso: prima si chiude.
            try? await archivio.chiudi(r.id, durata: durata)
            try? await archivio.elimina(r.id)
        } else {
            try? await archivio.chiudi(r.id, durata: durata)
            avviso("Riunione salvata", errore: false)
        }
        rilasciaAttivita()
        corrente = nil
        chiamataCorrente = nil
        origineCorrente = nil
        tornaANessuna()
        await ricarica()
        if !scarta, durata >= Self.durataMinima { suSalvata?() }
    }

    /// Chiude la pausa in corso all'istante `host` e la scrive nell'archivio.
    private func chiudiPausa(a host: UInt64) async {
        let inizio = inizioPausa
        inizioPausa = nil
        controllo.imposta(pausa: false)
        inPausa = false
        guard let inizio, let r = corrente, let origine = origineCorrente else { return }
        let fine = origine.secondi(a: host)
        guard fine > inizio else { return }
        try? await archivio.aggiungiPausa(r.id, Pausa(inizio: inizio, fine: fine))
    }

    /// Ferma le due tracce allo stesso istante e restituisce la durata della piu' lunga.
    private func fermaTracce(a host: UInt64) async -> TimeInterval {
        let mic = microfono, sis = sistema
        async let durataMicrofono = mic.ferma(a: host)
        async let durataSistema = sis.ferma(a: host)
        let (m, s) = await (durataMicrofono, durataSistema)
        return max(m, s)
    }

    private func registratore(di traccia: Traccia) -> any RegistratoreTraccia { traccia == .microfono ? microfono : sistema }

    /// Una traccia non partita (permesso ancora da dare, cuffie che cambiano modalita') si riprova per tutta la riunione:
    /// l'origine e' la stessa, quindi la parte persa diventa silenzio e il resto e' al minuto giusto.
    private func recupera(_ traccia: Traccia, su file: URL, origine: OrigineTempo, sessione: Int) {
        let segnali = self.segnali, attesa = attesaRecupero, registratore = registratore(di: traccia)
        recupero = (traccia, Task { [weak self] in
            while true {
                try? await Task.sleep(for: attesa)
                guard !Task.isCancelled, self?.sessioneAttiva == sessione else { return false }
                let partita = await Self.prova(registratore, su: file, origine: origine) {
                    segnali.yield(Segnale(sessione: sessione, traccia: traccia, evento: $0))
                }
                guard partita else { continue }
                if let self, self.sessioneAttiva == sessione {
                    self.tracceAttive.insert(traccia)
                    self.avviso(traccia == .microfono ? "Ora registro anche te" : "Ora registro anche gli altri", errore: false)
                }
                return true
            }
        })
    }

    private nonisolated static func prova(_ traccia: any RegistratoreTraccia, su file: URL, origine: OrigineTempo,
                                          suEvento: @escaping @Sendable (EventoTraccia) -> Void) async -> Bool {
        do {
            try await traccia.avvia(su: file, origine: origine, suEvento: suEvento)
            return true
        } catch {
            return false
        }
    }

    private func rilasciaAttivita() {
        if let attivita { ProcessInfo.processInfo.endActivity(attivita) }
        attivita = nil
    }

    /// Ogni minuto guarda lo spazio libero; sotto la soglia avvisa una volta sola per riunione.
    private func sorveglia(_ sessione: Int) {
        sorveglianza?.cancel()
        sorveglianza = Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.intervalloSpazio)
                guard !Task.isCancelled, let self, self.sessioneAttiva == sessione else { return }
                let libero = await self.archivio.libero()
                guard !Task.isCancelled, self.sessioneAttiva == sessione else { return }
                if libero < Self.liberoMinimo {
                    self.avviso("Disco quasi pieno", errore: true)
                    return
                }
            }
        }
    }

    // MARK: muto

    private func ascoltaMuto(_ lettore: any LettoreMuto, app: String, sessione: Int) {
        ascoltoMuto?.cancel()
        let attesa = attesaMuto
        ascoltoMuto = Task { [weak self] in
            let limite = ContinuousClock.now + attesa
            var avvisato = false
            while true {
                try? await Task.sleep(for: Self.intervalloMuto)
                guard !Task.isCancelled, self?.sessioneAttiva == sessione else { return }
                let letto = await lettore.inMuto(app: app)
                guard !Task.isCancelled, let self, self.sessioneAttiva == sessione else { return }
                self.segnaMuto(letto)
                self.controllaSospetto()
                if self.inMuto == nil, !avvisato, ContinuousClock.now >= limite {
                    avvisato = true
                    self.avviso("Non vedo se sei in muto: registro sempre la tua voce", errore: true)
                }
            }
        }
    }

    /// Se non si legge resta l'ultimo stato: con la scheda della chiamata nascosta il pulsante sparisce, il muto no.
    private func segnaMuto(_ letto: Bool?) {
        guard !mutoIgnorato, let letto, letto != inMuto else { return }
        interruttore.imposta(letto)
        inMuto = letto
    }

    /// In muto con una voce nel microfono mentre gli altri tacciono: dopo qualche secondo si avvisa, una volta.
    private func controllaSospetto() {
        guard inMuto == true, !inPausa, !mutoIgnorato else { sospetto = SospettoMuto(); return }
        let scattato = sospetto.passo(microfono: controllo.livelloInMuto, sistema: controllo.livello(.sistema),
                                      durata: Double(Self.intervalloMuto.components.attoseconds) / 1e18)
        if scattato, !sospettoMuto {
            sospettoMuto = true
            avviso("Risulti in muto, ma ti sento parlare", errore: true)
        }
    }

    /// Chi registra dice che non e' in muto: da qui alla fine della riunione la sua voce si registra sempre.
    public func registraComunque() {
        guard sospettoMuto || inMuto == true else { return }
        mutoIgnorato = true
        sospettoMuto = false
        interruttore.imposta(false)
        inMuto = nil
    }

    private func lasciaMuto() {
        ascoltoMuto?.cancel()
        ascoltoMuto = nil
        sospettoMuto = false
        mutoIgnorato = false
        sospetto = SospettoMuto()
        interruttore.imposta(false)
        inMuto = nil
    }

    // MARK: eventi delle tracce

    private func gestisci(_ segnale: Segnale) {
        guard segnale.sessione == sessioneAttiva, tracceAttive.contains(segnale.traccia) else { return }
        switch (segnale.evento, segnale.traccia) {
        case (.muta, .sistema): avviso("Da 2 minuti non sento gli altri: controlla l'audio", errore: true)
        // Il microfono muto e' normale: chi registra puo' stare zitto.
        case (.muta, .microfono): break
        case (.persa, .microfono): avviso("Microfono perso: provo a riprenderlo", errore: true)
        case (.persa, .sistema): avviso("Audio di sistema perso: provo a riprenderlo", errore: true)
        case (.ripresa, _): avviso("Registrazione ripresa", errore: false)
        case (.scritturaFallita, _): avviso("Non riesco a scrivere l'audio: controlla il disco", errore: true)
        }
    }

    private func avviso(_ testo: String, errore: Bool) { suAvviso?(testo, errore) }
}

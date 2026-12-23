import Foundation
import Observation

/// Runs the cycle of a meeting: asks, records the two tracks, closes.
/// Commands (call events, answers, start and stop) are processed one at a time in arrival order;
/// track events arrive on a separate queue and only become notices.
@MainActor @Observable
public final class CoordinatoreRiunioni {
    public private(set) var stato: StatoRiunioni = .nessuna
    public private(set) var riunioni: [Riunione] = []
    public private(set) var spazio: Int64 = 0
    /// Nil until it can be read from the call. While muted, the recording user's voice isn't written.
    public private(set) var inMuto: Bool?
    /// The call shows as muted but the microphone hears speech: mute may be misread. The recording user decides.
    public private(set) var sospettoMuto = false
    @ObservationIgnored private var sospetto = SospettoMuto()
    /// The recording user's choice for this meeting: the mute read from the call no longer counts.
    @ObservationIgnored private var mutoIgnorato = false
    /// The current recording is paused: the tracks write silence.
    public private(set) var inPausa = false
    /// Pause and volume of the tracks, shared with the recorders.
    @ObservationIgnored public let controllo: ControlloTracce
    /// Short notices for the indicator: text and whether it's an error.
    @ObservationIgnored public var suAvviso: ((String, Bool) -> Void)?
    /// A meeting has been closed and saved.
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
    /// The meeting from its creation in the store until the files are closed.
    @ObservationIgnored private var corrente: Riunione?
    /// The call being recorded; nil if started by hand with no call open.
    @ObservationIgnored private var chiamataCorrente: Chiamata?
    /// Time zero of the current meeting's tracks.
    @ObservationIgnored private var origineCorrente: OrigineTempo?
    /// Seconds from the start at which the current pause began.
    @ObservationIgnored private var inizioPausa: TimeInterval?
    /// Asked when a call starts: false means "don't ask about this one" (the person turned the question off,
    /// or excluded this app). The call is still remembered in `chiamataAperta`.
    @ObservationIgnored public var chiedere: (Chiamata) -> Bool = { _ in true }
    /// Asked before tying a recording started by hand to the open call: is that app using the microphone right now?
    /// The end of a call is only known half a minute later, and an app that keeps playing something never ends it:
    /// a recording tied to a call that is already over would stop by itself in the middle of a meeting.
    @ObservationIgnored public var viva: @Sendable (Chiamata) async -> Bool = { _ in true }
    /// Calls started and not ended yet, in order of start: asked about, declined or never asked.
    private var aperte: [Chiamata] = []
    /// The last started among the calls still open, whether asked about, declined or never asked; nil when there is none.
    public var chiamataAperta: Chiamata? { aperte.last }
    /// Open calls already asked about: not asked again until they end.
    @ObservationIgnored private var chieste: Set<String> = []
    /// Calls that arrived while busy, still open and never asked about.
    @ObservationIgnored private var inSospeso: [Chiamata] = []
    @ObservationIgnored private var sessioni = 0
    /// Session of the current tracks: events from other sessions are ignored.
    @ObservationIgnored private var sessioneAttiva: Int?
    @ObservationIgnored private var tracceAttive: Set<Traccia> = []
    @ObservationIgnored private var attivita: (any NSObjectProtocol)?
    @ObservationIgnored private var sorveglianza: Task<Void, Never>?

    /// Retries the track that didn't start; returns whether it started in the end.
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
        // A single queue for the events of all tracks: arrival order is preserved.
        Task { [weak self] in
            for await segnale in flusso { self?.gestisci(segnale) }
        }
        Task { await self.ricarica() }
    }

    deinit { segnali.finish() }

    // MARK: commands

    public func ricevi(_ evento: EventoChiamata) { accoda(.chiamata(evento)) }
    /// Answer to `chiede`.
    public func rispondi(registra: Bool) { accoda(.risposta(registra)) }
    /// Answer to `chiedeFine`.
    public func rispondiFine(ferma: Bool) { accoda(.rispostaFine(ferma)) }
    /// Manual start from the menu. With a call open, the recording belongs to that call.
    public func avviaAMano() { accoda(.aMano) }
    public func ferma() { accoda(.ferma) }
    /// Stops and discards the current recording: the folder goes to the Trash, no transcription.
    public func scarta() { accoda(.scarta) }
    public func pausa() { accoda(.pausa) }
    public func riprendi() { accoda(.riprendi) }
    /// Marks the current moment: a line shows up in the text at the right time.
    public func segna() { accoda(.segna) }

    /// Stops and waits for the files to be closed: for quitting the app.
    public func fermaEAttendi() async {
        await accoda(.ferma).value
    }

    public func elimina(_ id: UUID) async {
        guard id != corrente?.id else { return }
        try? await archivio.elimina(id)
        await ricarica()
    }

    public func cartella(per id: UUID) async -> URL { await archivio.cartella(per: id) }

    /// The audio files that exist, for playback: your voice and the others', aligned from second zero.
    public func audio(per id: UUID) async -> [URL] {
        var file: [URL] = []
        for traccia in [Traccia.microfono, .sistema] {
            if let url = await archivio.audio(per: id, traccia: traccia) { file.append(url) }
        }
        return file
    }

    /// Word timings of a transcribed meeting. Empty for meetings transcribed before they were saved.
    public func tempi(per id: UUID) async -> [TempiBattuta] {
        let file = await archivio.cartella(per: id).appendingPathComponent(TempiBattuta.nomeFile)
        guard let dati = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([TempiBattuta].self, from: dati)) ?? []
    }

    /// The waveform of a meeting. Computed from the audio the first time (a few seconds), then read from disk.
    /// One at a time: reading two whole tracks is heavy. Nil if there's no audio.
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

    /// Brings into the store a meeting recorded elsewhere. Transcription then picks it up like the others.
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

    /// Waits for the queued commands to finish.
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
            case .nessuna:
                var aperta = chiamataAperta
                if let c = aperta, !(await viva(c)) { aperta = nil }
                guard case .nessuna = stato else { return }
                // As after a yes: once recorded, this call isn't asked about again until it ends.
                if let aperta { chieste.insert(aperta.id) }
                await avvia(chiamata: aperta)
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

    // MARK: calls

    private func iniziata(_ c: Chiamata) {
        if !aperte.contains(where: { $0.id == c.id }) { aperte.append(c) }
        guard !chieste.contains(c.id), chiedere(c) else { return }
        if case .nessuna = stato {
            chieste.insert(c.id)
            stato = .chiede(c)
            // Already finds the microphone button: at start the read is immediate.
            if let lettoreMuto { Task { _ = await lettoreMuto.inMuto(app: c.id) } }
        } else if !inSospeso.contains(where: { $0.id == c.id }) {
            inSospeso.append(c)
        }
    }

    private func finita(_ c: Chiamata) async {
        aperte.removeAll { $0.id == c.id }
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

    /// Goes back to `nessuna`; if a call is still open and never asked about, asks right away.
    private func tornaANessuna() {
        stato = .nessuna
        if let lettoreMuto { Task { await lettoreMuto.finita() } }
        while !inSospeso.isEmpty {
            let prossima = inSospeso.removeFirst()
            // The setting may have changed while the call was waiting.
            guard !chieste.contains(prossima.id), chiedere(prossima) else { continue }
            chieste.insert(prossima.id)
            stato = .chiede(prossima)
            return
        }
    }

    // MARK: recording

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

        // Before the tracks: whoever joins a call already muted isn't recorded even at the start.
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
        // From here on, track events of this meeting no longer count.
        sessioneAttiva = nil
        tracceAttive = []
        sorveglianza?.cancel()
        sorveglianza = nil
        let host = mach_absolute_time()
        var durata = await fermaTracce(a: host)
        if let recupero {
            self.recupero = nil
            recupero.lavoro.cancel()
            // An in-flight attempt may succeed after the first `ferma`: stop again.
            if await recupero.lavoro.value {
                durata = max(durata, await registratore(di: recupero.traccia).ferma(a: host))
            }
        }
        // Only once the files are closed: the last words said while muted or paused must not end up on disk.
        lasciaMuto()
        if inizioPausa != nil { await chiudiPausa(a: host) }
        controllo.azzera()
        if scarta {
            try? await archivio.chiudi(r.id, durata: durata)
            try? await archivio.elimina(r.id)
            avviso("Registrazione eliminata", errore: false)
        } else if durata < Self.durataMinima {
            // The store doesn't delete a meeting still in progress: close it first.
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

    /// Closes the current pause at instant `host` and writes it to the store.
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

    /// Stops both tracks at the same instant and returns the duration of the longer one.
    private func fermaTracce(a host: UInt64) async -> TimeInterval {
        let mic = microfono, sis = sistema
        async let durataMicrofono = mic.ferma(a: host)
        async let durataSistema = sis.ferma(a: host)
        let (m, s) = await (durataMicrofono, durataSistema)
        return max(m, s)
    }

    private func registratore(di traccia: Traccia) -> any RegistratoreTraccia { traccia == .microfono ? microfono : sistema }

    /// A track that didn't start (permission still to grant, headphones switching mode) is retried all meeting long:
    /// the origin is the same, so the lost part becomes silence and the rest lands on the right minute.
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

    /// Checks free space every minute; below the threshold it warns only once per meeting.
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

    // MARK: mute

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

    /// If unreadable, the last state stays: with the call tab hidden the button disappears, the mute doesn't.
    private func segnaMuto(_ letto: Bool?) {
        guard !mutoIgnorato, let letto, letto != inMuto else { return }
        interruttore.imposta(letto)
        inMuto = letto
    }

    /// Muted with a voice in the microphone while the others are silent: after a few seconds it warns, once.
    private func controllaSospetto() {
        guard inMuto == true, !inPausa, !mutoIgnorato else { sospetto = SospettoMuto(); return }
        let scattato = sospetto.passo(microfono: controllo.livelloInMuto, sistema: controllo.livello(.sistema),
                                      durata: Double(Self.intervalloMuto.components.attoseconds) / 1e18)
        if scattato, !sospettoMuto {
            sospettoMuto = true
            avviso("Risulti in muto, ma ti sento parlare", errore: true)
        }
    }

    /// The recording user says they aren't muted: until the meeting ends their voice is always recorded.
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

    // MARK: track events

    private func gestisci(_ segnale: Segnale) {
        guard segnale.sessione == sessioneAttiva, tracceAttive.contains(segnale.traccia) else { return }
        switch (segnale.evento, segnale.traccia) {
        case (.muta, .sistema): avviso("Da 2 minuti non sento gli altri: controlla l'audio", errore: true)
        // A silent microphone is normal: the recording user may be keeping quiet.
        case (.muta, .microfono): break
        case (.persa, .microfono): avviso("Microfono perso: provo a riprenderlo", errore: true)
        case (.persa, .sistema): avviso("Audio di sistema perso: provo a riprenderlo", errore: true)
        case (.ripresa, _): avviso("Registrazione ripresa", errore: false)
        case (.scritturaFallita, _): avviso("Non riesco a scrivere l'audio: controlla il disco", errore: true)
        }
    }

    private func avviso(_ testo: String, errore: Bool) { suAvviso?(testo, errore) }
}

import Foundation

public enum ErroreMotore: Error, Equatable, Sendable { case tempoScaduto, terminato, rifiutata(String) }

/// Keeps the `staysaid-engine` process alive, kills it if it hangs and retries once.
public actor SupervisoreMotore: Trascrittore {
    private let eseguibile: URL
    /// Computed at every engine start: a model downloaded later is used without reopening Staysaid.
    private let argomenti: @Sendable () -> [String]
    private let margine: Duration
    /// Read every time the idle timer starts: a changed setting applies without reopening Staysaid.
    private let inattivita: @Sendable () -> Duration
    /// Idle time while the Mac is short on memory.
    private let inattivitaSottoPressione: Duration
    /// Margin for words and turns: these jobs are much longer than dictation.
    private let margineLungo: Duration

    private var processo: ProcessoMotore?
    // The actor is reentrant: the turn and the queue allow one request at a time, in arrival order.
    private var occupato = false
    private var coda: [CheckedContinuation<Void, Error>] = []
    /// Grows with each `chiudi()`: a request started earlier does not retry.
    private var epoca = 0
    /// Grows with each request: a stale idle timer closes nothing.
    private var generazione = 0
    private var timerInattivita: Task<Void, Never>?
    /// The system reported memory pressure: the model is given back sooner.
    private var memoriaScarsa = false
    /// Runs before a new engine process is started.
    private var allAvvio: (@Sendable () async -> Void)?
    /// Someone is about to need the engine (a dictation is being recorded): it must not leave meanwhile.
    private var trattenuto = false
    /// When the last request ended; nil while one is running or before the first.
    private var fermoDal: ContinuousClock.Instant?

    public init(eseguibile: URL, argomenti: [String], margine: Duration = .seconds(10), inattivita: Duration = .seconds(600), margineLungo: Duration = .seconds(60)) {
        self.init(eseguibile: eseguibile, argomentiAllAvvio: { argomenti }, margine: margine, inattivita: inattivita, margineLungo: margineLungo)
    }

    public init(eseguibile: URL, argomentiAllAvvio argomenti: @escaping @Sendable () -> [String], margine: Duration = .seconds(10), inattivita: Duration = .seconds(600), margineLungo: Duration = .seconds(60)) {
        self.init(eseguibile: eseguibile, argomentiAllAvvio: argomenti, margine: margine, attesaInattivita: { inattivita }, margineLungo: margineLungo)
    }

    public init(eseguibile: URL, argomentiAllAvvio argomenti: @escaping @Sendable () -> [String], margine: Duration = .seconds(10),
                attesaInattivita: @escaping @Sendable () -> Duration, inattivitaSottoPressione: Duration = .seconds(30),
                margineLungo: Duration = .seconds(60)) {
        self.margineLungo = margineLungo
        self.eseguibile = eseguibile
        self.argomenti = argomenti
        self.margine = margine
        self.inattivita = attesaInattivita
        self.inattivitaSottoPressione = inattivitaSottoPressione
    }

    deinit {
        timerInattivita?.cancel()
        processo?.termina()
    }

    public func trascrivi(_ audio: URL, stile: Stile, lingua: String?) async throws -> String {
        let richiesta = Richiesta(audio: audio.path, stile: stile, lingua: lingua ?? "auto")
        return try await esegui(richiesta, scadenza: margine + Self.durata(audio)) { $0.testo } mancante: { "risposta senza testo" }
    }

    public func parole(_ audio: URL) async throws -> [Parola] {
        let richiesta = Richiesta(audio: audio.path, stile: .fedele, compito: .parole)
        return try await esegui(richiesta, scadenza: margineLungo + Self.durata(audio)) { $0.parole } mancante: { "risposta senza parole" }
    }

    public func turni(_ audio: URL) async throws -> [Turno] {
        let richiesta = Richiesta(audio: audio.path, stile: .fedele, compito: .turni)
        return try await esegui(richiesta, scadenza: margineLungo + Self.durata(audio)) { $0.turni } mancante: { "risposta senza turni" }
    }

    /// One turn, the timeout, one retry: the same for every task.
    private func esegui<T>(_ richiesta: Richiesta, scadenza: Duration, estrai: (Risposta) -> T?, mancante: () -> String) async throws -> T {
        let mia = epoca
        try await prendiTurno()
        defer { lasciaTurno() }
        timerInattivita?.cancel()
        timerInattivita = nil
        fermoDal = nil
        generazione += 1

        var ultimo = ErroreMotore.terminato
        for _ in 0..<2 {
            // A new process loads its own copy of the model: first the other engine gives its copy back, if idle.
            if processo?.vivo != true { await allAvvio?() }
            guard epoca == mia else { throw ErroreMotore.terminato }
            let risposta: Risposta
            do {
                risposta = try await tentativo(richiesta, scadenza: scadenza)
            } catch {
                ultimo = (error as? ErroreMotore) ?? .terminato
                continue
            }
            if let errore = risposta.errore { throw ErroreMotore.rifiutata(errore) }
            guard let valore = estrai(risposta) else { throw ErroreMotore.rifiutata(mancante()) }
            return valore
        }
        guard epoca == mia else { throw ErroreMotore.terminato }
        throw ultimo
    }

    public func chiudi() async {
        epoca += 1
        timerInattivita?.cancel()
        timerInattivita = nil
        let inAttesa = coda
        coda = []
        for c in inAttesa { c.resume(throwing: ErroreMotore.terminato) }
        processo?.termina()
        processo = nil
    }

    // MARK: - Memory

    /// Gives the model back now, unless a request is running or queued, the engine is held,
    /// or it worked less than `riposo` ago (a job made of several requests has short gaps between them).
    /// The next request starts a new process.
    public func rilascia(seFermoDa riposo: Duration = .zero) {
        guard !occupato, !trattenuto, let p = processo else { return }
        if riposo > .zero {
            guard let fermoDal, ContinuousClock.now - fermoDal >= riposo else { return }
        }
        timerInattivita?.cancel()
        timerInattivita = nil
        processo = nil
        p.chiudiIngresso()
    }

    /// The system reports memory pressure, or its end. Under pressure an idle engine leaves after a few seconds.
    public func memoria(scarsa: Bool) {
        memoriaScarsa = scarsa
        guard scarsa, !occupato, !trattenuto, processo != nil else { return }
        programmaInattivita()
    }

    /// While held, an idle engine stays: a dictation being recorded will need it at the end.
    /// Letting go starts the idle time again.
    public func trattieni(_ si: Bool) {
        guard si != trattenuto else { return }
        trattenuto = si
        if si {
            timerInattivita?.cancel()
            timerInattivita = nil
        } else if !occupato, processo != nil {
            programmaInattivita()
        }
    }

    /// `azione` runs every time a new engine process is about to start.
    public func quandoAvvia(_ azione: @escaping @Sendable () async -> Void) {
        allAvvio = azione
    }

    // MARK: - Turn

    private func prendiTurno() async throws {
        guard occupato else { occupato = true; return }
        try await withCheckedThrowingContinuation { coda.append($0) }
    }

    private func lasciaTurno() {
        if coda.isEmpty {
            occupato = false
            fermoDal = .now
            if !trattenuto { programmaInattivita() }
        } else {
            // The turn passes straight to the first in the queue: `occupato` stays true.
            coda.removeFirst().resume()
        }
    }

    // MARK: - Process

    private func tentativo(_ richiesta: Richiesta, scadenza: Duration) async throws -> Risposta {
        let p: ProcessoMotore
        if let attuale = processo, attuale.vivo {
            p = attuale
        } else {
            processo?.termina()
            processo = nil
            do { p = try ProcessoMotore(eseguibile: eseguibile, argomenti: argomenti()) } catch { throw ErroreMotore.terminato }
            processo = p
        }
        do {
            return try await p.invia(richiesta, scadenza: scadenza)
        } catch {
            if processo === p { processo = nil }
            p.termina()
            throw error
        }
    }

    private func programmaInattivita() {
        let g = generazione
        let scelta = inattivita()
        let attesa = memoriaScarsa ? min(scelta, inattivitaSottoPressione) : scelta
        timerInattivita?.cancel()
        timerInattivita = Task { [weak self] in
            try? await Task.sleep(for: attesa)
            if Task.isCancelled { return }
            await self?.inattivo(g)
        }
    }

    private func inattivo(_ g: Int) {
        guard g == generazione, !occupato, !trattenuto, let p = processo else { return }
        processo = nil
        p.chiudiIngresso()
    }

    /// 16 kHz 16-bit mono PCM WAV: (bytes - 44) / 32000 seconds, never negative.
    static func durata(_ audio: URL) -> Duration {
        let attributi = try? FileManager.default.attributesOfItem(atPath: audio.path)
        let byte = (attributi?[.size] as? NSNumber)?.int64Value ?? 44
        return .seconds(max(0, Double(byte - 44) / 32000))
    }
}

/// One engine process. Mutable state lives under `lock`; continuations are always resumed outside the lock.
final class ProcessoMotore: @unchecked Sendable {
    private let processo = Process()
    private let entrata: FileHandle
    private let scrittura = DispatchQueue(label: "voce.motore.scrittura")
    private let lock = NSLock()
    private var buffer = Data()
    private var attesa: (id: UUID, cont: CheckedContinuation<Risposta, Error>)?
    /// The process has exited (termination handler).
    private var morto = false
    /// The process takes no more requests: stdout closed, killed or terminated.
    private var finito = false

    init(eseguibile: URL, argomenti: [String]) throws {
        let ingresso = Pipe(), uscita = Pipe(), errori = Pipe()
        entrata = ingresso.fileHandleForWriting
        // Writing to a dead process must yield EPIPE, not a SIGPIPE that would kill the app.
        _ = fcntl(entrata.fileDescriptor, F_SETNOSIGPIPE, 1)
        processo.executableURL = eseguibile
        processo.arguments = argomenti
        processo.standardInput = ingresso
        processo.standardOutput = uscita
        processo.standardError = errori

        // stderr is always drained, otherwise the engine blocks on a full pipe.
        errori.fileHandleForReading.readabilityHandler = { h in
            if h.availableData.isEmpty { h.readabilityHandler = nil }
        }
        uscita.fileHandleForReading.readabilityHandler = { [weak self] h in
            let dati = h.availableData
            if dati.isEmpty {
                h.readabilityHandler = nil
                self?.fine()
            } else {
                self?.ricevi(dati)
            }
        }
        processo.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.morto = true }
            // Lines written before exiting can arrive after termination: a short grace period.
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(200)) { self.fine() }
        }
        do {
            try processo.run()
        } catch {
            uscita.fileHandleForReading.readabilityHandler = nil
            errori.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    var vivo: Bool { lock.withLock { !morto && !finito } }

    func invia(_ richiesta: Richiesta, scadenza: Duration) async throws -> Risposta {
        var codificata = try JSONEncoder().encode(richiesta)
        codificata.append(10)
        let riga = codificata
        let id = richiesta.id
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Risposta, Error>) in
            let accettata = lock.withLock { () -> Bool in
                guard !morto, !finito, attesa == nil else { return false }
                attesa = (id, cont)
                return true
            }
            guard accettata else { cont.resume(throwing: ErroreMotore.terminato); return }
            // Writes go on their own queue: a full pipe doesn't block the concurrency threads.
            scrittura.async { [entrata = self.entrata] in try? entrata.write(contentsOf: riga) }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.intervallo(scadenza)) { [weak self] in
                self?.scaduto(id)
            }
        }
    }

    /// Closes stdin: the engine exits by itself. If still alive after ten seconds, terminates it.
    func chiudiIngresso() {
        lock.withLock { finito = true }
        scrittura.async { [entrata = self.entrata] in try? entrata.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(10)) { self.termina() }
    }

    /// Fails the pending request with `terminato`, then SIGTERM and, after two seconds, SIGKILL.
    func termina() {
        fine()
        guard segnala(SIGTERM) else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(2)) { _ = self.segnala(SIGKILL) }
    }

    // MARK: - Private

    private func ricevi(_ dati: Data) {
        var righe: [Data] = []
        lock.withLock {
            buffer.append(dati)
            while let a = buffer.firstIndex(of: 10) {
                righe.append(Data(buffer[buffer.startIndex..<a]))
                buffer.removeSubrange(buffer.startIndex...a)
            }
        }
        for riga in righe {
            // Non-JSON lines or lines with a different id are ignored.
            guard let risposta = try? JSONDecoder().decode(Risposta.self, from: riga) else { continue }
            let cont = lock.withLock { () -> CheckedContinuation<Risposta, Error>? in
                guard let a = attesa, a.id == risposta.id else { return nil }
                attesa = nil
                return a.cont
            }
            cont?.resume(returning: risposta)
        }
    }

    private func fine() {
        let cont = lock.withLock { () -> CheckedContinuation<Risposta, Error>? in
            finito = true
            defer { attesa = nil }
            return attesa?.cont
        }
        cont?.resume(throwing: ErroreMotore.terminato)
    }

    private func scaduto(_ id: UUID) {
        let cont = lock.withLock { () -> CheckedContinuation<Risposta, Error>? in
            guard let a = attesa, a.id == id else { return nil }
            attesa = nil
            finito = true
            return a.cont
        }
        guard let cont else { return }
        _ = segnala(SIGKILL)
        cont.resume(throwing: ErroreMotore.tempoScaduto)
    }

    /// Sends a signal if the process hasn't exited yet. Returns false if it was already dead.
    @discardableResult
    private func segnala(_ segnale: Int32) -> Bool {
        lock.withLock {
            guard !morto else { return false }
            kill(processo.processIdentifier, segnale)
            return true
        }
    }

    private static func intervallo(_ d: Duration) -> DispatchTimeInterval {
        let c = d.components
        let secondi = min(max(c.seconds, 0), 1_000_000)
        let nano = Int(secondi) * 1_000_000_000 + Int(c.attoseconds / 1_000_000_000)
        return .nanoseconds(max(0, nano))
    }
}

extension SupervisoreMotore: MotoreRiunioni {}

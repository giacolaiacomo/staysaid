import Foundation

public enum ErroreMotore: Error, Equatable, Sendable { case tempoScaduto, terminato, rifiutata(String) }

/// Tiene vivo il processo `voce-motore`, lo uccide se si blocca e riprova una volta.
public actor SupervisoreMotore: Trascrittore {
    private let eseguibile: URL
    /// Calcolati a ogni avvio del motore: un modello scaricato dopo si usa senza riaprire Voce.
    private let argomenti: @Sendable () -> [String]
    private let margine: Duration
    private let inattivita: Duration
    /// Margine di parole e turni: sono lavori molto più lunghi della dettatura.
    private let margineLungo: Duration

    private var processo: ProcessoMotore?
    // L'actor è rientrante: il turno e la coda tengono una richiesta alla volta, in ordine di arrivo.
    private var occupato = false
    private var coda: [CheckedContinuation<Void, Error>] = []
    /// Cresce a ogni `chiudi()`: una richiesta partita prima non riprova.
    private var epoca = 0
    /// Cresce a ogni richiesta: un timer di inattività vecchio non chiude niente.
    private var generazione = 0
    private var timerInattivita: Task<Void, Never>?

    public init(eseguibile: URL, argomenti: [String], margine: Duration = .seconds(10), inattivita: Duration = .seconds(600), margineLungo: Duration = .seconds(60)) {
        self.init(eseguibile: eseguibile, argomentiAllAvvio: { argomenti }, margine: margine, inattivita: inattivita, margineLungo: margineLungo)
    }

    public init(eseguibile: URL, argomentiAllAvvio argomenti: @escaping @Sendable () -> [String], margine: Duration = .seconds(10), inattivita: Duration = .seconds(600), margineLungo: Duration = .seconds(60)) {
        self.margineLungo = margineLungo
        self.eseguibile = eseguibile
        self.argomenti = argomenti
        self.margine = margine
        self.inattivita = inattivita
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

    /// Un turno, la scadenza, un nuovo tentativo: uguale per ogni compito.
    private func esegui<T>(_ richiesta: Richiesta, scadenza: Duration, estrai: (Risposta) -> T?, mancante: () -> String) async throws -> T {
        let mia = epoca
        try await prendiTurno()
        defer { lasciaTurno() }
        timerInattivita?.cancel()
        timerInattivita = nil
        generazione += 1

        var ultimo = ErroreMotore.terminato
        for _ in 0..<2 {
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

    // MARK: - Turno

    private func prendiTurno() async throws {
        guard occupato else { occupato = true; return }
        try await withCheckedThrowingContinuation { coda.append($0) }
    }

    private func lasciaTurno() {
        if coda.isEmpty {
            occupato = false
            programmaInattivita()
        } else {
            // Il turno passa direttamente al primo in coda: `occupato` resta vero.
            coda.removeFirst().resume()
        }
    }

    // MARK: - Processo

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
        let attesa = inattivita
        timerInattivita = Task { [weak self] in
            try? await Task.sleep(for: attesa)
            if Task.isCancelled { return }
            await self?.inattivo(g)
        }
    }

    private func inattivo(_ g: Int) {
        guard g == generazione, !occupato, let p = processo else { return }
        processo = nil
        p.chiudiIngresso()
    }

    /// WAV PCM 16 bit mono a 16 kHz: (byte - 44) / 32000 secondi, mai negativa.
    static func durata(_ audio: URL) -> Duration {
        let attributi = try? FileManager.default.attributesOfItem(atPath: audio.path)
        let byte = (attributi?[.size] as? NSNumber)?.int64Value ?? 44
        return .seconds(max(0, Double(byte - 44) / 32000))
    }
}

/// Un processo del motore. Lo stato mutabile sta sotto `lock`; le continuation si riprendono sempre fuori dal lock.
final class ProcessoMotore: @unchecked Sendable {
    private let processo = Process()
    private let entrata: FileHandle
    private let scrittura = DispatchQueue(label: "voce.motore.scrittura")
    private let lock = NSLock()
    private var buffer = Data()
    private var attesa: (id: UUID, cont: CheckedContinuation<Risposta, Error>)?
    /// Il processo è uscito (handler di terminazione).
    private var morto = false
    /// Il processo non serve più richieste: stdout chiuso, ucciso o terminato.
    private var finito = false

    init(eseguibile: URL, argomenti: [String]) throws {
        let ingresso = Pipe(), uscita = Pipe(), errori = Pipe()
        entrata = ingresso.fileHandleForWriting
        // Scrivere su un processo morto deve dare EPIPE, non SIGPIPE che ucciderebbe l'app.
        _ = fcntl(entrata.fileDescriptor, F_SETNOSIGPIPE, 1)
        processo.executableURL = eseguibile
        processo.arguments = argomenti
        processo.standardInput = ingresso
        processo.standardOutput = uscita
        processo.standardError = errori

        // stderr si svuota sempre, altrimenti il motore si blocca a pipe piena.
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
            // Le righe scritte prima di uscire possono arrivare dopo la terminazione: un attimo di grazia.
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
            // La scrittura va su una coda sua: una pipe piena non blocca i thread della concorrenza.
            scrittura.async { [entrata = self.entrata] in try? entrata.write(contentsOf: riga) }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.intervallo(scadenza)) { [weak self] in
                self?.scaduto(id)
            }
        }
    }

    /// Chiude stdin: il motore esce da solo. Se dopo dieci secondi è ancora vivo, lo termina.
    func chiudiIngresso() {
        lock.withLock { finito = true }
        scrittura.async { [entrata = self.entrata] in try? entrata.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(10)) { self.termina() }
    }

    /// Fa fallire la richiesta in attesa con `terminato`, poi SIGTERM e, dopo due secondi, SIGKILL.
    func termina() {
        fine()
        guard segnala(SIGTERM) else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(2)) { _ = self.segnala(SIGKILL) }
    }

    // MARK: - Privati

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
            // Righe non JSON o con un id diverso si ignorano.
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

    /// Manda un segnale se il processo non è ancora uscito. Restituisce false se era già morto.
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

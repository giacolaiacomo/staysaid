import Darwin
import Foundation

/// The language model on this Mac: llama.cpp's server in a process of its own, listening only on this machine behind a random key.
/// It exists for the length of one recap: `chiudi()` ends the process and the memory goes back at once.
public actor ServerRecap: SessioneRecap {
    private let eseguibile: URL
    private let modello: URL
    private let registro: URL?
    private let contesto: Int
    private let attesaAvvio: Duration

    /// Stays set until the process is really gone, so that nobody starts a second one meanwhile.
    private var figlio: ProcessoRecap?
    /// Nil before `avvia()` and from the moment `chiudi()` begins.
    private var sessione: URLSession?

    /// `registro` is a file where the process id is kept while the engine runs, so that a later launch can find one left behind by a crash.
    public init(eseguibile: URL, modello: URL, registro: URL? = nil, contesto: Int = 8192, attesaAvvio: Duration = .seconds(120)) {
        self.eseguibile = eseguibile
        self.modello = modello
        self.registro = registro
        self.contesto = contesto
        self.attesaAvvio = attesaAvvio
    }

    /// Starts the process and waits until it answers. Throws `motoreAssente`, `modelloAssente` or `nonParte`.
    public func avvia() async throws {
        while let figlio {
            if figlio.vivo, sessione != nil { return }
            // Dead on its own, or being closed: wait until it is out of the way.
            await chiudi()
        }

        // From here to the assignment of `figlio` nothing suspends: two calls can't start two processes.
        guard FileManager.default.isExecutableFile(atPath: eseguibile.path) else { throw ErroreRecap.motoreAssente }
        guard FileManager.default.fileExists(atPath: modello.path) else { throw ErroreRecap.modelloAssente }
        if Task.isCancelled { throw ErroreRecap.annullato }
        guard let porta = Self.portaLibera() else { throw ErroreRecap.nonParte }

        let argomenti = [
            "-m", modello.path,
            "--host", "127.0.0.1",
            "--port", String(porta),
            "-c", String(contesto),
            "-np", "1",
            "-ngl", "99",
            "--reasoning", "off",
            "--no-webui",
            "--cache-ram", "0",
            "--sleep-idle-seconds", "60",
            "--log-disable",
        ]
        let nuovo: ProcessoRecap
        do {
            nuovo = try ProcessoRecap(eseguibile: eseguibile, argomenti: argomenti, porta: porta, chiave: Self.chiaveCasuale())
        } catch {
            throw ErroreRecap.nonParte
        }
        let rete = Self.nuovaSessione()
        figlio = nuovo
        sessione = rete
        scriviRegistro(pid: nuovo.pid)

        do {
            try await attendi(nuovo, su: rete)
        } catch {
            if figlio === nuovo { await chiudi() }
            throw error
        }
    }

    public func rispondi(_ domanda: DomandaRecap) async throws -> String {
        guard let figlio, figlio.vivo, let sessione else { throw ErroreRecap.nonParte }
        // A schema that isn't JSON: the same answer the server would give.
        guard let corpo = Self.corpo(domanda) else { throw ErroreRecap.rifiutata(400) }

        var richiesta = URLRequest(url: figlio.indirizzo("v1/chat/completions"))
        richiesta.httpMethod = "POST"
        richiesta.timeoutInterval = Self.tempoMassimo
        richiesta.setValue("application/json", forHTTPHeaderField: "Content-Type")
        richiesta.setValue("Bearer \(figlio.chiave)", forHTTPHeaderField: "Authorization")
        richiesta.httpBody = corpo

        let risposta: RispostaHTTP
        do {
            risposta = try await invia(richiesta, su: sessione)
        } catch {
            let codice = (error as? URLError)?.code
            if Task.isCancelled || codice == URLError.Code.cancelled { throw ErroreRecap.annullato }
            if codice == URLError.Code.timedOut { throw ErroreRecap.tempoScaduto }
            throw ErroreRecap.nonParte
        }
        guard risposta.stato == 200 else { throw ErroreRecap.rifiutata(risposta.stato) }
        let uscita = try? JSONDecoder().decode(Uscita.self, from: risposta.dati)
        return uscita?.choices.first?.message?.content ?? ""
    }

    public func chiudi() async {
        // Requests still waiting end with `annullato`.
        sessione?.invalidateAndCancel()
        sessione = nil
        guard let figlio else { return }
        await figlio.termina()
        // While waiting, another call may have finished the job and a new engine may have started: its file isn't ours to remove.
        guard self.figlio === figlio else { return }
        self.figlio = nil
        if let registro { try? FileManager.default.removeItem(at: registro) }
    }

    /// Ends an engine left running by an earlier launch that crashed, if `registro` names a live process whose program is `eseguibile`.
    /// Blocks for up to two seconds when there is one to end.
    public static func spegniRimasto(registro: URL, eseguibile: URL) {
        defer { try? FileManager.default.removeItem(at: registro) }
        guard let testo = try? String(contentsOf: registro, encoding: .utf8),
              let prima = testo.split(separator: "\n", omittingEmptySubsequences: false).first,
              let pid = pid_t(prima.trimmingCharacters(in: .whitespaces)), pid > 1
        else { return }

        // Asked again before every signal: the pid may pass to another program at any time.
        let atteso = percorsoVero(eseguibile.path)
        func motoreVivo() -> Bool { programma(di: pid).map { percorsoVero($0) == atteso } ?? false }

        guard motoreVivo() else { return }
        kill(pid, SIGTERM)
        let limite = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < limite {
            if !motoreVivo() { return }
            usleep(20_000)
        }
        if motoreVivo() { kill(pid, SIGKILL) }
    }

    // MARK: - Start

    /// Asks `/health` until it says 200: the server answers 503 while it loads the model.
    private func attendi(_ processo: ProcessoRecap, su rete: URLSession) async throws {
        let limite = ContinuousClock.now + attesaAvvio
        var sonda = URLRequest(url: processo.indirizzo("health"))
        while true {
            // `sessione` changes when someone calls `chiudi()` during the wait.
            if Task.isCancelled || sessione !== rete { throw ErroreRecap.annullato }
            let resta = ContinuousClock.now.duration(to: limite)
            guard processo.vivo, resta > .zero else { throw ErroreRecap.nonParte }

            sonda.timeoutInterval = min(2, max(0.1, resta / Duration.seconds(1)))
            let risposta = try? await invia(sonda, su: rete)
            if risposta?.stato == 200, processo.vivo, sessione === rete, !Task.isCancelled { return }
            // Cancelled: the check at the top of the loop ends the wait.
            try? await Task.sleep(for: min(.milliseconds(250), resta))
        }
    }

    /// A port nobody is using on this machine: the system picks it, the engine takes it right after.
    private static func portaLibera() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var indirizzo = sockaddr_in()
        indirizzo.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        indirizzo.sin_family = sa_family_t(AF_INET)
        indirizzo.sin_addr.s_addr = inet_addr("127.0.0.1")
        indirizzo.sin_port = 0
        let riuscito = withUnsafeMutablePointer(to: &indirizzo) { puntatore in
            puntatore.withMemoryRebound(to: sockaddr.self, capacity: 1) { generico in
                var lunghezza = socklen_t(MemoryLayout<sockaddr_in>.size)
                guard bind(fd, generico, lunghezza) == 0 else { return false }
                return getsockname(fd, generico, &lunghezza) == 0
            }
        }
        guard riuscito, indirizzo.sin_port != 0 else { return nil }
        return UInt16(bigEndian: indirizzo.sin_port)
    }

    /// 32 random bytes in hexadecimal.
    private static func chiaveCasuale() -> String {
        (0..<32).map { _ in String(format: "%02x", Int(UInt8.random(in: UInt8.min...UInt8.max))) }.joined()
    }

    /// Without the file the engine works all the same: a failed write doesn't stop the recap.
    private func scriviRegistro(pid: pid_t) {
        guard let registro else { return }
        try? Data("\(pid)\n\(eseguibile.path)\n".utf8).write(to: registro, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: registro.path)
    }

    // MARK: - Requests

    /// Longest time for one request, in seconds.
    private static let tempoMassimo: TimeInterval = 600

    private struct RispostaHTTP: Sendable {
        let dati: Data
        let stato: Int
    }

    private struct Uscita: Decodable {
        struct Scelta: Decodable { let message: Messaggio? }
        struct Messaggio: Decodable { let content: String? }
        let choices: [Scelta]
    }

    private struct Corpo: Encodable {
        struct Messaggio: Encodable { let role: String; let content: String }
        let messages: [Messaggio]
        let temperature: Double
        let max_tokens: Int
        let cache_prompt: Bool
    }

    private static func nuovaSessione() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        // A system proxy must never see these requests.
        c.connectionProxyDictionary = [:]
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = tempoMassimo
        c.timeoutIntervalForResource = tempoMassimo
        return URLSession(configuration: c)
    }

    /// The body of a request. Nil when the schema isn't a JSON object.
    /// The schema goes in as it was written, not decoded and encoded again: that would shuffle its keys, and the model writes the fields in the schema's order.
    private static func corpo(_ domanda: DomandaRecap) -> Data? {
        let base = Corpo(messages: [.init(role: "system", content: domanda.sistema), .init(role: "user", content: domanda.richiesta)],
                         temperature: domanda.temperatura, max_tokens: domanda.massimo, cache_prompt: false)
        guard var corpo = try? JSONEncoder().encode(base) else { return nil }
        guard let schema = domanda.schema else { return corpo }
        guard (try? JSONSerialization.jsonObject(with: schema)) is [String: Any] else { return nil }
        corpo.removeLast() // the closing brace
        corpo.append(Data(#","response_format":{"type":"json_schema","json_schema":{"name":"uscita","strict":true,"schema":"#.utf8))
        corpo.append(schema)
        corpo.append(Data("}}}".utf8))
        return corpo
    }

    /// The task is created here and not by `URLSession.data(for:)`, which leaves the actor first: a `chiudi()` in between
    /// would invalidate the session, and creating a task on an invalid session crashes the app.
    private func invia(_ richiesta: URLRequest, su rete: URLSession) async throws -> RispostaHTTP {
        let interruttore = InterruttoreRichiesta()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RispostaHTTP, any Error>) in
                interruttore.avvia(rete.dataTask(with: richiesta) { dati, risposta, errore in
                    if let errore {
                        cont.resume(throwing: errore)
                    } else {
                        cont.resume(returning: RispostaHTTP(dati: dati ?? Data(), stato: (risposta as? HTTPURLResponse)?.statusCode ?? 0))
                    }
                })
            }
        } onCancel: {
            interruttore.annulla()
        }
    }

    // MARK: - Leftover engine

    /// The program a live process is running. Nil if there is no such process.
    private static func programma(di pid: pid_t) -> String? {
        let capienza = 4 * Int(MAXPATHLEN) // PROC_PIDPATHINFO_MAXSIZE
        var byte = [UInt8](repeating: 0, count: capienza)
        let lunghezza = proc_pidpath(pid, &byte, UInt32(capienza))
        guard lunghezza > 0 else { return nil }
        return String(decoding: byte.prefix(Int(lunghezza)), as: UTF8.self)
    }

    /// The path with every symbolic link resolved, or as it is when the file is gone.
    private static func percorsoVero(_ percorso: String) -> String {
        guard let vero = realpath(percorso, nil) else { return percorso }
        defer { free(vero) }
        return String(cString: vero)
    }
}

/// The engine's process. It never outlives this object.
private final class ProcessoRecap: @unchecked Sendable {
    let porta: UInt16
    let chiave: String
    /// Written once, before the object leaves `init`.
    private(set) var pid: pid_t = 0

    private let processo = Process()
    /// Guards `uscito` and wakes up whoever waits for it.
    private let condizione = NSCondition()
    private var uscito = false

    init(eseguibile: URL, argomenti: [String], porta: UInt16, chiave: String) throws {
        self.porta = porta
        self.chiave = chiave
        processo.executableURL = eseguibile
        processo.arguments = argomenti
        // In the environment and not among the arguments, which any program can read with `ps`.
        processo.environment = ProcessInfo.processInfo.environment.merging(["LLAMA_API_KEY": chiave]) { _, nuova in nuova }
        processo.standardInput = FileHandle.nullDevice
        processo.standardOutput = FileHandle.nullDevice
        processo.standardError = FileHandle.nullDevice
        processo.terminationHandler = { [weak self] _ in self?.segnaUscito() }
        try processo.run()
        pid = processo.processIdentifier
    }

    deinit { segnala(SIGKILL) }

    var vivo: Bool { condizione.withLock { !uscito } }

    func indirizzo(_ percorso: String) -> URL { URL(string: "http://127.0.0.1:\(porta)/\(percorso)")! }

    /// SIGTERM, then SIGKILL after three seconds. Returns when the process is gone, even if the calling task was cancelled:
    /// the wait is on a thread of its own because `Task.sleep` returns at once in a cancelled task.
    func termina() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                self.segnala(SIGTERM)
                if !self.attendiUscita(entro: 3) {
                    self.segnala(SIGKILL)
                    _ = self.attendiUscita(entro: 3)
                }
                cont.resume()
            }
        }
    }

    private func segnaUscito() {
        condizione.withLock {
            uscito = true
            condizione.broadcast()
        }
    }

    private func attendiUscita(entro secondi: TimeInterval) -> Bool {
        let limite = Date(timeIntervalSinceNow: secondi)
        return condizione.withLock {
            while !uscito, condizione.wait(until: limite) {}
            return uscito
        }
    }

    /// The pid is 0 if the process never started: `kill(0, …)` would hit this app.
    private func segnala(_ segnale: Int32) {
        condizione.withLock {
            if !uscito, pid > 0 { _ = kill(pid, segnale) }
        }
    }
}

/// Ties a network request to the task that waits for it: cancelling one cancels the other.
private final class InterruttoreRichiesta: @unchecked Sendable {
    private let lock = NSLock()
    private var richiesta: URLSessionTask?
    private var annullata = false

    func avvia(_ nuova: URLSessionTask) {
        let subito = lock.withLock { () -> Bool in
            richiesta = nuova
            return annullata
        }
        nuova.resume()
        if subito { nuova.cancel() }
    }

    func annulla() {
        let daFermare = lock.withLock { () -> URLSessionTask? in
            annullata = true
            return richiesta
        }
        daFermare?.cancel()
    }
}

import CryptoKit
import Foundation

/// A model Staysaid downloads on first launch. Size and hash are fixed: a different file is thrown away.
public struct ModelloRemoto: Sendable, Identifiable {
    public let nome: String
    public let indirizzo: URL
    public let destinazione: URL
    public let byte: Int64
    public let sha256: String

    public init(nome: String, indirizzo: URL, destinazione: URL, byte: Int64, sha256: String) {
        self.nome = nome; self.indirizzo = indirizzo; self.destinazione = destinazione; self.byte = byte; self.sha256 = sha256
    }

    public var id: String { destinazione.lastPathComponent }
    public var presente: Bool { FileManager.default.fileExists(atPath: destinazione.path) }
    /// Written here while downloading: if the network drops it resumes from where it was.
    public var parziale: URL { destinazione.appendingPathExtension("parziale") }
}

public enum ErroreScaricamento: Error, Equatable {
    /// The network dropped: the downloaded part stays, it can be resumed.
    case interrotto
    case risposta(Int)
    case spazio
    /// The file received is not the expected one.
    case contenutoDiverso
}

public enum ScaricaModelli {
    /// Downloads the model, checks it and puts it in place. `avanzamento` receives the bytes already on disk.
    public static func scarica(_ modello: ModelloRemoto, avanzamento: @escaping @Sendable (Int64) -> Void) async throws {
        let fm = FileManager.default
        guard !modello.presente else { return avanzamento(modello.byte) }
        try fm.createDirectory(at: modello.destinazione.deletingLastPathComponent(), withIntermediateDirectories: true)

        var presenti = dimensione(modello.parziale)
        if presenti > modello.byte {
            try? fm.removeItem(at: modello.parziale)
            presenti = 0
        }
        if presenti < modello.byte {
            let liberi = (try? modello.parziale.deletingLastPathComponent()
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? nil
            if let liberi, liberi < modello.byte - presenti + 500_000_000 { throw ErroreScaricamento.spazio }
            try await ricevi(modello, da: presenti, avanzamento: avanzamento)
        }

        guard dimensione(modello.parziale) == modello.byte else {
            if dimensione(modello.parziale) > modello.byte { try? fm.removeItem(at: modello.parziale) }
            throw ErroreScaricamento.interrotto
        }
        guard try impronta(modello.parziale) == modello.sha256.lowercased() else {
            try? fm.removeItem(at: modello.parziale)
            throw ErroreScaricamento.contenutoDiverso
        }
        try fm.moveItem(at: modello.parziale, to: modello.destinazione)
        avanzamento(modello.byte)
    }

    public static func dimensione(_ file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    static func impronta(_ file: URL) throws -> String {
        let lettore = try FileHandle(forReadingFrom: file)
        defer { try? lettore.close() }
        var sha = SHA256()
        while let pezzo = try lettore.read(upToCount: 4 << 20), !pezzo.isEmpty { sha.update(data: pezzo) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func ricevi(_ modello: ModelloRemoto, da presenti: Int64,
                               avanzamento: @escaping @Sendable (Int64) -> Void) async throws {
        var richiesta = URLRequest(url: modello.indirizzo)
        richiesta.timeoutInterval = 60
        if presenti > 0 { richiesta.setValue("bytes=\(presenti)-", forHTTPHeaderField: "Range") }
        let ricevitore = Ricevitore(file: modello.parziale, presenti: presenti, avanzamento: avanzamento)
        let coda = OperationQueue()
        coda.maxConcurrentOperationCount = 1
        let sessione = URLSession(configuration: .ephemeral, delegate: ricevitore, delegateQueue: coda)
        defer { sessione.finishTasksAndInvalidate() }
        let compito = sessione.dataTask(with: richiesta)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                ricevitore.fine = c
                compito.resume()
            }
        } onCancel: {
            compito.cancel()
        }
    }
}

/// Writes chunks to disk as they arrive. All methods run on the session's serial queue.
private final class Ricevitore: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: URL
    private var scritti: Int64
    private var avvisati: Int64
    private let avanzamento: @Sendable (Int64) -> Void
    private var penna: FileHandle?
    private var errore: (any Error)?
    var fine: CheckedContinuation<Void, any Error>?

    init(file: URL, presenti: Int64, avanzamento: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.scritti = presenti
        self.avvisati = presenti
        self.avanzamento = avanzamento
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        var daCapo = true
        if let http = response as? HTTPURLResponse {
            switch http.statusCode {
            case 206: daCapo = false
            case 200: break
            default:
                errore = ErroreScaricamento.risposta(http.statusCode)
                return completionHandler(.cancel)
            }
        }
        do {
            if daCapo || !FileManager.default.fileExists(atPath: file.path) {
                try Data().write(to: file)
                scritti = 0
                avvisati = 0
            }
            let penna = try FileHandle(forWritingTo: file)
            try penna.seekToEnd()
            self.penna = penna
            completionHandler(.allow)
        } catch {
            errore = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try penna?.write(contentsOf: data)
            scritti += Int64(data.count)
            if scritti - avvisati >= 2 << 20 {
                avvisati = scritti
                avanzamento(scritti)
            }
        } catch {
            errore = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? penna?.close()
        penna = nil
        avanzamento(scritti)
        let continuazione = fine
        fine = nil
        if let errore { continuazione?.resume(throwing: errore) }
        else if error != nil { continuazione?.resume(throwing: Task.isCancelled ? CancellationError() as any Error : ErroreScaricamento.interrotto) }
        else { continuazione?.resume() }
    }
}

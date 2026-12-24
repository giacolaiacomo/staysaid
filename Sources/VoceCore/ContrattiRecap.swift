import CryptoKit
import Foundation

/// One point of a meeting recap, tied to the line of the transcript it comes from.
public struct PuntoRecap: Codable, Equatable, Sendable, Identifiable {
    /// `punto` is a key point of the discussion: a conclusion, a figure, a problem, a proposal. Most of a real meeting is that.
    public enum Tipo: String, Codable, Sendable, CaseIterable { case decisione, compito, domanda, punto }

    public var id: UUID
    public var tipo: Tipo
    public var testo: String
    /// The speaker label as the transcript had it when the recap was written («Tu», «Persona 3», a name). Nil when nobody owns the point.
    public var chi: String?
    /// `TestoRiunione.Riga.id` of the line the point comes from.
    public var riga: Int
    /// The time written on that line, in seconds from the start.
    public var secondi: TimeInterval
    /// True when a check in code could not confirm the point, for instance a number that isn't in the lines around it.
    public var daControllare: Bool?

    public init(id: UUID = UUID(), tipo: Tipo, testo: String, chi: String? = nil, riga: Int, secondi: TimeInterval, daControllare: Bool? = nil) {
        self.id = id; self.tipo = tipo; self.testo = testo; self.chi = chi; self.riga = riga; self.secondi = secondi
        self.daControllare = daControllare
    }
}

/// The recap of a meeting, in the file `recap.json` inside its folder. Never inside `riunione.json`, which the app rewrites from memory.
public struct RecapRiunione: Codable, Equatable, Sendable {
    public enum Autore: Codable, Equatable, Sendable {
        /// A model running on this Mac; `modello` is its display name.
        case mac(modello: String)
        /// An assistant connected through `staysaid-mcp`.
        case assistente(nome: String?)
        /// A service reached with the person's own key.
        case servizio(nome: String, modello: String)
    }

    public static let nomeFile = "recap.json"

    public var creato: Date
    public var autore: Autore
    public var punti: [PuntoRecap]
    /// A few sentences on top, when asked for.
    public var riassunto: String?
    /// Fingerprint of the transcript the recap was written from: when it no longer matches, the recap is stale.
    public var impronta: String

    public init(creato: Date = Date(), autore: Autore, punti: [PuntoRecap], riassunto: String? = nil, impronta: String) {
        self.creato = creato; self.autore = autore; self.punti = punti; self.riassunto = riassunto; self.impronta = impronta
    }

    /// Nil if the file is missing or unreadable.
    public static func leggi(in cartella: URL) -> RecapRiunione? {
        guard let dati = try? Data(contentsOf: cartella.appendingPathComponent(nomeFile)) else { return nil }
        return try? JSONDecoder().decode(RecapRiunione.self, from: dati)
    }

    /// Atomic write, readable only by the user (0600).
    public func scrivi(in cartella: URL) throws {
        let file = cartella.appendingPathComponent(Self.nomeFile)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public static func cancella(in cartella: URL) {
        try? FileManager.default.removeItem(at: cartella.appendingPathComponent(nomeFile))
    }

    /// The recap after a speaker label changed («Persona 3» became «Marta»): the owner of each point and the label inside the sentences.
    public func rinominato(da vecchio: String, a nuovo: String) -> RecapRiunione {
        guard !vecchio.isEmpty, vecchio != nuovo else { return self }
        var copia = self
        copia.punti = punti.map { punto in
            var p = punto
            if p.chi == vecchio { p.chi = nuovo }
            p.testo = Self.sostituisci(vecchio, con: nuovo, in: p.testo)
            return p
        }
        copia.riassunto = riassunto.map { Self.sostituisci(vecchio, con: nuovo, in: $0) }
        return copia
    }

    /// Whole-label replacement: «Persona 1» must not touch «Persona 12».
    private static func sostituisci(_ vecchio: String, con nuovo: String, in testo: String) -> String {
        let modello = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: vecchio) + "(?![\\p{L}\\p{N}])"
        guard let regola = try? NSRegularExpression(pattern: modello) else { return testo }
        return regola.stringByReplacingMatches(in: testo, range: NSRange(testo.startIndex..., in: testo),
                                               withTemplate: NSRegularExpression.escapedTemplate(for: nuovo))
    }

    /// SHA-256 of what was said, line by line. Speaker names stay out: giving «Persona 3» a name doesn't make a recap stale.
    public static func impronta(di testo: TestoRiunione) -> String {
        let detto = testo.righe.filter { $0.chi != nil }.map(\.testo).joined(separator: "\n")
        return SHA256.hash(data: Data(detto.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// One request to a language model.
public struct DomandaRecap: Equatable, Sendable {
    public var sistema: String
    public var richiesta: String
    /// The JSON Schema the answer must follow, as JSON. Nil for free text.
    public var schema: Data?
    /// Most tokens the model may write.
    public var massimo: Int
    public var temperatura: Double

    public init(sistema: String, richiesta: String, schema: Data? = nil, massimo: Int, temperatura: Double = 0) {
        self.sistema = sistema; self.richiesta = richiesta; self.schema = schema; self.massimo = massimo; self.temperatura = temperatura
    }
}

/// Something that answers a request: the model on this Mac today, a service tomorrow, a fake in tests.
public protocol ModelloRecap: Sendable {
    func rispondi(_ domanda: DomandaRecap) async throws -> String
}

/// A model that holds memory while it is open and gives it back when closed.
public protocol SessioneRecap: ModelloRecap {
    func chiudi() async
}

public enum ErroreRecap: Error, Equatable, Sendable {
    /// The engine isn't inside the app (a build made without `scripts/prepara-recap.sh`).
    case motoreAssente
    /// The model file isn't on disk.
    case modelloAssente
    /// The engine didn't come up in time.
    case nonParte
    case tempoScaduto
    /// The engine answered with this HTTP status.
    case rifiutata(Int)
    case annullato
    /// The meeting has no transcript to read.
    case senzaTesto
    /// The model answered twice with something that holds no list of points.
    case illeggibile
}

/// The language the request to the model is written in: the meeting's own, because the model follows it.
public enum LinguaRecap: String, Codable, Sendable { case italiano, inglese }

/// What the app is doing about the recap of one meeting. Whether a recap exists is told by its file.
public enum StatoRecap: Equatable, Sendable {
    case fermo
    case inCoda
    /// From 0 to 1.
    case inCorso(Double)
    case errore(ErroreRecap)
}

/// A model for the recap that runs on this Mac.
public struct ModelloLocaleRecap: Sendable, Identifiable {
    public let id: String
    public let nome: String
    public let file: ModelloRemoto
    /// Memory held while it works, measured on an M5 with an 8k context.
    public let memoriaGB: Double
    /// Seconds for an hour of meeting, measured on an M5.
    public let secondiPerOra: Int
}

public enum ModelliRecap {
    public static let preciso = "gemma-4-e4b"
    public static let leggero = "qwen-3.5-4b"

    /// The models offered, most precise first. Addresses are pinned to a commit: the file can't change under us.
    public static func tutti(in cartella: URL) -> [ModelloLocaleRecap] {
        [
            ModelloLocaleRecap(
                id: preciso, nome: "Gemma 4 E4B",
                file: ModelloRemoto(
                    nome: "Gemma 4 E4B",
                    indirizzo: URL(string: "https://huggingface.co/unsloth/gemma-4-E4B-it-GGUF/resolve/bfc15c382204943c3a8fff0c750b94ae2364d7a3/gemma-4-E4B-it-Q4_K_M.gguf")!,
                    destinazione: cartella.appendingPathComponent("gemma-4-E4B-it-Q4_K_M.gguf"),
                    byte: 4_977_171_584, sha256: "85a896a047553e842f25297ee5b031d64ff30147d9c4af17b1e4b394cd1fab87"),
                memoriaGB: 5.3, secondiPerOra: 336),
            ModelloLocaleRecap(
                id: leggero, nome: "Qwen 3.5 4B",
                file: ModelloRemoto(
                    nome: "Qwen 3.5 4B",
                    indirizzo: URL(string: "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523/Qwen3.5-4B-Q4_K_M.gguf")!,
                    destinazione: cartella.appendingPathComponent("Qwen3.5-4B-Q4_K_M.gguf"),
                    byte: 2_740_937_888, sha256: "00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4"),
                memoriaGB: 3.4, secondiPerOra: 192),
        ]
    }

    /// The model proposed for a Mac with this much memory: the precise one from 16 GB up, the light one below.
    public static func proposto(ramGB: Int) -> String { ramGB >= 16 ? preciso : leggero }
}

/// How a program running alongside Staysaid (the server for assistants) tells the app that a recap changed on disk.
public enum SegnaleRecap {
    private static let nome = Notification.Name("it.gianlucola.staysaid.recap")

    public static func manda(_ id: UUID) {
        DistributedNotificationCenter.default().postNotificationName(nome, object: id.uuidString, userInfo: nil, deliverImmediately: true)
    }

    /// Calls `azione` on the main queue with the meeting's id. Keep the returned token for as long as you listen.
    public static func ascolta(_ azione: @escaping @Sendable (UUID) -> Void) -> any NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(forName: nome, object: nil, queue: .main) { nota in
            guard let testo = nota.object as? String, let id = UUID(uuidString: testo) else { return }
            azione(id)
        }
    }
}

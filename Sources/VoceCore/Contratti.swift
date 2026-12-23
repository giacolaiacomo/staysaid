import Foundation

public enum Stile: String, Codable, Sendable { case pulito, fedele }

/// `testo`: dictation. `parole`: words with timestamps, automatic language. `turni`: who speaks when.
public enum Compito: String, Codable, Sendable { case testo, parole, turni }

/// App-engine protocol: one JSON line per message, over stdin and stdout.
public struct Richiesta: Codable, Sendable {
    public let id: UUID
    public let audio: String
    public let stile: Stile
    /// Nil means `testo`.
    public var compito: Compito?
    /// Dictation language: a code ("it", "en"), or "auto" to let the model detect it. Nil means "it".
    public var lingua: String?
    public init(id: UUID = UUID(), audio: String, stile: Stile, compito: Compito? = nil, lingua: String? = nil) {
        self.id = id; self.audio = audio; self.stile = stile; self.compito = compito; self.lingua = lingua
    }
}

public struct Risposta: Codable, Sendable {
    public let id: UUID
    public let testo: String?
    public let errore: String?
    public let millisecondi: Int
    public var parole: [Parola]?
    public var turni: [Turno]?
    public init(id: UUID, testo: String?, errore: String?, millisecondi: Int) {
        self.id = id; self.testo = testo; self.errore = errore; self.millisecondi = millisecondi
    }
}

public protocol Trascrittore: Sendable {
    /// `lingua` nil: the model detects it.
    func trascrivi(_ audio: URL, stile: Stile, lingua: String?) async throws -> String
}

extension Trascrittore {
    public func trascrivi(_ audio: URL, stile: Stile) async throws -> String {
        try await trascrivi(audio, stile: stile, lingua: nil)
    }
}

/// The user's dictation choices, read on every transcription.
public struct OpzioniDettatura: Sendable, Equatable {
    public var stile: Stile
    /// Nil: the model detects it.
    public var lingua: String?
    public init(stile: Stile = .pulito, lingua: String? = nil) { self.stile = stile; self.lingua = lingua }
}

/// Things that happened to a dictation that leave no text: the indicator reports them.
public enum AvvisoDettatura: Sendable, Equatable { case troppoCorta, nessunaParola, annullata, fermataPerSilenzio }

public protocol Registratore: Sendable {
    func avvia(su file: URL) async throws
    func ferma() async throws -> TimeInterval
}

/// `nonConfermato`: pasted, but the app underneath doesn't allow verifying it. The text also stays on the clipboard.
public enum EsitoInserimento: Sendable { case inserito, nonConfermato, negliAppunti }
public protocol Inseritore: Sendable { func inserisci(_ testo: String) async -> EsitoInserimento }

public enum StatoDettatura: Equatable, Sendable { case ferma, registra(inizio: Date), trascrive, errore(String) }

public struct Dettatura: Codable, Identifiable, Sendable {
    public let id: UUID
    public let data: Date
    public let durata: TimeInterval
    public var testo: String?
    public var audio: String?
    public var errore: String?
    public init(id: UUID = UUID(), data: Date, durata: TimeInterval, testo: String? = nil, audio: String? = nil, errore: String? = nil) {
        self.id = id; self.data = data; self.durata = durata; self.testo = testo; self.audio = audio; self.errore = errore
    }
}

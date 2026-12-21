import Foundation

public enum Stile: String, Codable, Sendable { case pulito, fedele }

/// `testo`: dettatura. `parole`: parole con gli istanti, lingua automatica. `turni`: chi parla quando.
public enum Compito: String, Codable, Sendable { case testo, parole, turni }

/// Protocollo app-motore: una riga JSON per messaggio, su stdin e stdout.
public struct Richiesta: Codable, Sendable {
    public let id: UUID
    public let audio: String
    public let stile: Stile
    /// Nil vale `testo`.
    public var compito: Compito?
    /// Lingua della dettatura: un codice («it», «en»), oppure «auto» perche' la riconosca il modello. Nil vale «it».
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
    /// `lingua` nil: la riconosce il modello.
    func trascrivi(_ audio: URL, stile: Stile, lingua: String?) async throws -> String
}

extension Trascrittore {
    public func trascrivi(_ audio: URL, stile: Stile) async throws -> String {
        try await trascrivi(audio, stile: stile, lingua: nil)
    }
}

/// Le scelte dell'utente per la dettatura, lette a ogni trascrizione.
public struct OpzioniDettatura: Sendable, Equatable {
    public var stile: Stile
    /// Nil: la riconosce il modello.
    public var lingua: String?
    public init(stile: Stile = .pulito, lingua: String? = nil) { self.stile = stile; self.lingua = lingua }
}

/// Cose successe a una dettatura che non lasciano testo: l'indicatore le dice.
public enum AvvisoDettatura: Sendable, Equatable { case troppoCorta, nessunaParola, annullata, fermataPerSilenzio }

public protocol Registratore: Sendable {
    func avvia(su file: URL) async throws
    func ferma() async throws -> TimeInterval
}

/// `nonConfermato`: incollato, ma l'app sotto non lascia verificare. Il testo resta anche negli appunti.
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

import Foundation

/// Le impronte delle voci di una riunione, nel file `voci.json` dentro la sua cartella.
/// Restano su questo Mac: non entrano in `Riunione`, nelle segnalazioni ne' nel server per gli assistenti.
public struct VociRiunione: Codable, Equatable, Sendable {
    public static let nomeFile = "voci.json"
    /// Il modello che ha calcolato le impronte: impronte di modelli diversi non si confrontano.
    public var modello: String
    /// Numero di «Persona N» (come stringa, per il JSON) → impronta.
    public var impronte: [String: [Float]]
    /// Numero di persona → nomi proposti a cui l'utente ha detto no.
    public var rifiutate: [String: [String]]

    public init(modello: String, impronte: [String: [Float]] = [:], rifiutate: [String: [String]] = [:]) {
        self.modello = modello; self.impronte = impronte; self.rifiutate = rifiutate
    }

    /// Nil se il file manca o non si legge.
    public static func leggi(in cartella: URL) -> VociRiunione? { nil }
    /// Scrittura atomica, leggibile solo dall'utente (0600).
    public func scrivi(in cartella: URL) throws {}
    public static func cancella(in cartella: URL) {}
}

/// Una voce a cui l'utente ha dato un nome in una riunione.
public struct VoceNota: Equatable, Sendable {
    public let nome: String
    public let impronta: [Float]
    public init(nome: String, impronta: [Float]) { self.nome = nome; self.impronta = impronta }
}

/// «Persona `numero` sembra `nome`»: si mostra, non si applica da sola.
public struct PropostaVoce: Equatable, Sendable, Identifiable {
    public let numero: Int
    public let nome: String
    public let somiglianza: Float
    public var id: Int { numero }
    public init(numero: Int, nome: String, somiglianza: Float) { self.numero = numero; self.nome = nome; self.somiglianza = somiglianza }
}

public enum ConfrontoVoci {
    /// Somiglianza minima per proporre un nome. Misurata su sette riunioni: stessa persona mai sotto 0,69, persone diverse mai sopra 0,50.
    public static let soglia: Float = 0.60
    /// Secondi di voce pulita sotto i quali una persona non ha impronta.
    public static let voceMinima: TimeInterval = 40

    /// Coseno tra due impronte; 0 se sono vuote o di lunghezza diversa.
    public static func somiglianza(_ a: [Float], _ b: [Float]) -> Float { 0 }

    /// I tratti di ogni «Persona N» dalle battute appena composte. Vedi il brief del pezzo `confronto`.
    public static func tratti(da battute: [Battuta]) -> [Int: [TrattoVoce]] { [:] }

    /// Lo stesso per una riunione gia' trascritta, dal suo Markdown e da `battute.json`. Nil se non combaciano.
    public static func tratti(markdown: String, tempi: [TempiBattuta], persone: [String: String]) -> [Int: [TrattoVoce]]? { nil }

    /// Le voci con un nome nelle altre riunioni.
    public static func note(da riunioni: [(riunione: Riunione, voci: VociRiunione)], esclusa: UUID, modello: String) -> [VoceNota] { [] }

    /// Le proposte per le persone ancora senza nome di una riunione.
    public static func proposte(riunione: Riunione, voci: VociRiunione, note: [VoceNota]) -> [PropostaVoce] { [] }
}

import Foundation

/// Una parola con i suoi istanti, in secondi dall'inizio della riunione.
public struct Parola: Codable, Equatable, Sendable {
    public var inizio: TimeInterval
    public var fine: TimeInterval
    public var testo: String
    public init(inizio: TimeInterval, fine: TimeInterval, testo: String) { self.inizio = inizio; self.fine = fine; self.testo = testo }
}

/// Un tratto in cui parla una persona; `persona` parte da 0.
public struct Turno: Codable, Equatable, Sendable {
    public var inizio: TimeInterval
    public var fine: TimeInterval
    public var persona: Int
    public init(inizio: TimeInterval, fine: TimeInterval, persona: Int) { self.inizio = inizio; self.fine = fine; self.persona = persona }
}

/// Il motore visto dalla trascrizione delle riunioni.
public protocol MotoreRiunioni: Sendable {
    /// Parola per parola, lingua riconosciuta dal modello.
    func parole(_ audio: URL) async throws -> [Parola]
    func turni(_ audio: URL) async throws -> [Turno]
}

/// Dal microfono di una riunione tiene solo i momenti in cui parla chi registra.
public protocol SeparatoreVoce: Sendable {
    /// Scrive in `uscita` un WAV 16 kHz mono lungo quanto `microfono`, con silenzio dove parla solo l'eco degli altri.
    func separa(microfono: URL, sistema: URL, uscita: URL) async throws
}

public enum StatoTrascrizione: String, Codable, Sendable { case daFare, inCorso, fatta, fallita }

public enum Parlante: Equatable, Hashable, Sendable {
    case tu
    /// Numerata da 1 nell'ordine in cui prende la parola.
    case persona(Int)
    /// Senza separazione delle voci.
    case altri
}

public struct Battuta: Equatable, Sendable {
    public var parlante: Parlante
    public var inizio: TimeInterval
    public var fine: TimeInterval
    public var testo: String
    /// Quando comincia ogni parola di `testo` (i pezzi separati da uno spazio). Serve a seguire l'audio sul testo.
    public var tempi: [TimeInterval] = []
    public init(parlante: Parlante, inizio: TimeInterval, fine: TimeInterval, testo: String) {
        self.parlante = parlante; self.inizio = inizio; self.fine = fine; self.testo = testo
    }
    /// I tempi delle parole accompagnano la battuta ma non la distinguono.
    public static func == (a: Battuta, b: Battuta) -> Bool {
        a.parlante == b.parlante && a.inizio == b.inizio && a.fine == b.fine && a.testo == b.testo
    }
}

/// I tempi di una battuta come si salvano accanto all'audio: una voce per battuta, nell'ordine del testo.
public struct TempiBattuta: Codable, Equatable, Sendable {
    public static let nomeFile = "battute.json"
    public let inizio: TimeInterval
    public let fine: TimeInterval
    /// L'inizio di ogni parola del testo della battuta.
    public let tempi: [TimeInterval]
    public init(_ battuta: Battuta) {
        func tondo(_ t: TimeInterval) -> TimeInterval { (t * 100).rounded() / 100 }
        inizio = tondo(battuta.inizio); fine = tondo(battuta.fine); tempi = battuta.tempi.map(tondo)
    }
}

public enum ErroreAudio: Error, Equatable, Sendable { case illeggibile, conversioneNonRiuscita }

/// Un tratto di audio in cui parla una sola persona, in secondi dall'inizio della riunione.
public struct TrattoVoce: Codable, Equatable, Sendable {
    public var inizio: TimeInterval
    public var fine: TimeInterval
    public init(inizio: TimeInterval, fine: TimeInterval) { self.inizio = inizio; self.fine = fine }
}

/// Calcola l'impronta della voce di ogni persona di una riunione. La chiave e' il numero di «Persona N».
public protocol CalcolatoreImpronte: Sendable {
    /// `wav`: 16 kHz mono. Una persona di cui non si riesce a calcolare l'impronta non compare nel risultato.
    func impronte(wav: URL, tratti: [Int: [TrattoVoce]]) async throws -> [Int: [Float]]
}

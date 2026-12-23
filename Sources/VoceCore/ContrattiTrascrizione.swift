import Foundation

/// A word with its timestamps, in seconds from the start of the meeting.
public struct Parola: Codable, Equatable, Sendable {
    public var inizio: TimeInterval
    public var fine: TimeInterval
    public var testo: String
    public init(inizio: TimeInterval, fine: TimeInterval, testo: String) { self.inizio = inizio; self.fine = fine; self.testo = testo }
}

/// A stretch where one person speaks; `persona` starts at 0.
public struct Turno: Codable, Equatable, Sendable {
    public var inizio: TimeInterval
    public var fine: TimeInterval
    public var persona: Int
    public init(inizio: TimeInterval, fine: TimeInterval, persona: Int) { self.inizio = inizio; self.fine = fine; self.persona = persona }
}

/// The engine as seen by meeting transcription.
public protocol MotoreRiunioni: Sendable {
    /// Word by word, language detected by the model.
    func parole(_ audio: URL) async throws -> [Parola]
    func turni(_ audio: URL) async throws -> [Turno]
}

/// From a meeting's microphone keeps only the moments where the person recording is speaking.
public protocol SeparatoreVoce: Sendable {
    /// Writes to `uscita` a 16 kHz mono WAV as long as `microfono`, with silence where only the others' echo is heard.
    func separa(microfono: URL, sistema: URL, uscita: URL) async throws
}

public enum StatoTrascrizione: String, Codable, Sendable { case daFare, inCorso, fatta, fallita }

public enum Parlante: Equatable, Hashable, Sendable {
    case tu
    /// Numbered from 1 in the order they first speak.
    case persona(Int)
    /// Without speaker separation.
    case altri
}

public struct Battuta: Equatable, Sendable {
    public var parlante: Parlante
    public var inizio: TimeInterval
    public var fine: TimeInterval
    public var testo: String
    /// When each word of `testo` starts (the pieces separated by a space). Used to follow the audio on the text.
    public var tempi: [TimeInterval] = []
    public init(parlante: Parlante, inizio: TimeInterval, fine: TimeInterval, testo: String) {
        self.parlante = parlante; self.inizio = inizio; self.fine = fine; self.testo = testo
    }
    /// Word timings travel with the line but don't distinguish it.
    public static func == (a: Battuta, b: Battuta) -> Bool {
        a.parlante == b.parlante && a.inizio == b.inizio && a.fine == b.fine && a.testo == b.testo
    }
}

/// A line's timings as saved next to the audio: one entry per line, in text order.
public struct TempiBattuta: Codable, Equatable, Sendable {
    public static let nomeFile = "battute.json"
    public let inizio: TimeInterval
    public let fine: TimeInterval
    /// The start of each word in the line's text.
    public let tempi: [TimeInterval]
    public init(_ battuta: Battuta) {
        func tondo(_ t: TimeInterval) -> TimeInterval { (t * 100).rounded() / 100 }
        inizio = tondo(battuta.inizio); fine = tondo(battuta.fine); tempi = battuta.tempi.map(tondo)
    }
}

public enum ErroreAudio: Error, Equatable, Sendable { case illeggibile, conversioneNonRiuscita }

/// A stretch of audio where only one person speaks, in seconds from the start of the meeting.
public struct TrattoVoce: Codable, Equatable, Sendable {
    public var inizio: TimeInterval
    public var fine: TimeInterval
    public init(inizio: TimeInterval, fine: TimeInterval) { self.inizio = inizio; self.fine = fine }
}

/// Computes the voice print of each person in a meeting. The key is the number in «Persona N».
public protocol CalcolatoreImpronte: Sendable {
    /// `wav`: 16 kHz mono. A person whose voice print can't be computed doesn't appear in the result.
    func impronte(wav: URL, tratti: [Int: [TrattoVoce]]) async throws -> [Int: [Float]]
}

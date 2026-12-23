import Foundation
import Observation
import Synchronization

public enum Traccia: String, Codable, CaseIterable, Sendable { case microfono, sistema }

public enum StatoRiunione: String, Codable, Sendable { case inCorso, completa, interrotta }

public struct Riunione: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let inizio: Date
    /// Name of the call's app; nil if started by hand.
    public let app: String?
    public var durata: TimeInterval
    public var stato: StatoRiunione
    /// Nil in meetings saved before transcription: means `daFare`.
    public var trascrizione: StatoTrascrizione?
    /// Path of the Markdown file.
    public var testo: String?
    public var erroreTrascrizione: String?
    /// True if the audio comes from an imported file rather than a Staysaid recording. Nil for recorded meetings.
    public var importata: Bool?
    /// Moments marked during the recording, in seconds from the start. Nil if none.
    public var segni: [TimeInterval]?
    /// Paused stretches, in seconds from the start: the tracks hold silence there. Nil if none.
    public var pause: [Pausa]?
    /// Name given by the user or taken from the calendar. Nil until someone provides one.
    public var nome: String?
    /// Real names of the people, by number («1» for Persona 1): they come from outside, with an outcome. Nil if none.
    public var persone: [String: String]?
    /// Version of the last applied outcome.
    public var versioneEsito: Int?
    public init(id: UUID = UUID(), inizio: Date, app: String?, durata: TimeInterval = 0, stato: StatoRiunione = .inCorso) {
        self.id = id; self.inizio = inizio; self.app = app; self.durata = durata; self.stato = stato
    }

    /// Stable meeting code, written in the text: the first eight digits of the identifier.
    public var codice: String { String(id.uuidString.prefix(8)).lowercased() }

    /// The name, or else what is known about the meeting: «Audio importato», the call's app, «Riunione».
    public var titolo: String {
        if let nome { return nome }
        if importata == true { return "Audio importato" }
        return app ?? "Riunione"
    }

    /// A name as it gets saved: no control characters or newlines, no surrounding spaces, 80 characters at most.
    /// Nil if nothing is left.
    public static func nomePulito(_ testo: String) -> String? {
        let scalari = testo.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : Character($0) }
        let pulito = String(String(scalari).trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            .trimmingCharacters(in: .whitespaces)
        return pulito.isEmpty ? nil : pulito
    }
}

public struct Pausa: Codable, Equatable, Sendable {
    public let inizio: TimeInterval
    public let fine: TimeInterval
    public init(inizio: TimeInterval, fine: TimeInterval) { self.inizio = inizio; self.fine = fine }
}

/// What another program derived from a meeting's text: a title and the real names of the people.
public struct EsitoRiunione: Codable, Equatable, Sendable {
    /// The code written in the text.
    public let riunione: String
    /// Grows with each correction: an outcome already applied, or older, is ignored.
    public let versione: Int
    public let titolo: String?
    /// From person number («1») to name. Only confident identifications.
    public let persone: [String: String]?
    public init(riunione: String, versione: Int, titolo: String? = nil, persone: [String: String]? = nil) {
        self.riunione = riunione; self.versione = versione; self.titolo = titolo; self.persone = persone
    }

    /// The people as they get saved: valid number and clean name, without the characters that would break the bold.
    public var personePulite: [String: String] {
        var pulite: [String: String] = [:]
        for (numero, nome) in persone ?? [:] {
            guard let n = Int(numero), n > 0,
                  let pulito = Riunione.nomePulito(nome.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: ":", with: ""))
            else { continue }
            pulite[String(n)] = String(pulito.prefix(60))
        }
        return pulite
    }
}

/// Passes between the coordinator and the recorders while recording: pause one way, volume the other.
/// Can be read and written from any thread.
public final class ControlloTracce: Sendable {
    private let pausa = Atomic<Bool>(false)
    private let livelloMicrofono = Atomic<UInt32>(0)
    private let livelloSistema = Atomic<UInt32>(0)
    private let livelloNonScritto = Atomic<UInt32>(0)

    public init() {}

    /// 0...1, of what the microphone hears while the call shows as muted and silence goes to disk.
    /// Only used to catch a misread mute: it isn't saved.
    public var livelloInMuto: Float { Float(bitPattern: livelloNonScritto.load(ordering: .relaxed)) }

    func misuraInMuto<C: Collection>(_ campioni: C) where C.Element == Int16 {
        livelloNonScritto.store(Self.valore(campioni).bitPattern, ordering: .relaxed)
    }

    /// RMS in dBFS, from -50 (0) to 0 (1).
    static func valore<C: Collection>(_ campioni: C) -> Float where C.Element == Int16 {
        guard !campioni.isEmpty else { return 0 }
        var somma: Double = 0
        for c in campioni { let v = Double(c); somma += v * v }
        let rms = (somma / Double(campioni.count)).squareRoot() / 32_768
        let db = rms > 0 ? 20 * log10(rms) : -100
        return Float(min(max((db + 50) / 50, 0), 1))
    }

    /// While paused the tracks write silence: time goes on, the voice never reaches disk.
    public var inPausa: Bool { pausa.load(ordering: .relaxed) }
    public func imposta(pausa valore: Bool) { pausa.store(valore, ordering: .relaxed) }

    /// 0...1, of what the track has just written to disk.
    public func livello(_ traccia: Traccia) -> Float {
        let bit = traccia == .microfono ? livelloMicrofono.load(ordering: .relaxed) : livelloSistema.load(ordering: .relaxed)
        return Float(bitPattern: bit)
    }

    /// Measures a written stretch: RMS in dBFS, from -50 (0) to 0 (1).
    func misura<C: Collection>(_ campioni: C, traccia: Traccia) where C.Element == Int16 {
        guard !campioni.isEmpty else { return }
        let valore = Self.valore(campioni)
        if traccia == .microfono {
            livelloMicrofono.store(valore.bitPattern, ordering: .relaxed)
        } else {
            livelloSistema.store(valore.bitPattern, ordering: .relaxed)
        }
    }

    func azzera() {
        livelloMicrofono.store(0, ordering: .relaxed)
        livelloSistema.store(0, ordering: .relaxed)
        livelloNonScritto.store(0, ordering: .relaxed)
    }
}

/// Time zero shared by the two tracks, on the `mach_absolute_time` clock.
public struct OrigineTempo: Equatable, Sendable {
    public let host: UInt64
    public init(host: UInt64 = mach_absolute_time()) { self.host = host }

    private static let nanoPerTick: Double = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom)
    }()

    /// Seconds from the origin; negative if `host` comes before it.
    public func secondi(a host: UInt64) -> TimeInterval {
        let ticks = host >= self.host ? Double(host - self.host) : -Double(self.host - host)
        return ticks * Self.nanoPerTick / 1e9
    }
}

public enum EventoTraccia: Equatable, Sendable {
    /// No sound for the maximum time. Once per silent period.
    case muta
    /// Capture stopped and we're trying to reattach it.
    case persa
    /// Capture resumed after `persa`.
    case ripresa
    /// The file can no longer be written (disk full or other). Only once.
    case scritturaFallita
}

/// Records one track of a meeting. After `avvia` it never gives up on its own: it retries until `ferma` arrives.
public protocol RegistratoreTraccia: Sendable {
    /// 16 kHz mono 16-bit WAV aligned to `origine`. Events arrive on any thread.
    func avvia(su file: URL, origine: OrigineTempo, suEvento: @escaping @Sendable (EventoTraccia) -> Void) async throws
    /// Pads with silence up to `host`, closes the file and returns the written duration. Without `avvia` returns 0.
    func ferma(a host: UInt64) async -> TimeInterval
}

/// An app using microphone and audio output at the same time.
public struct Chiamata: Equatable, Sendable {
    /// Bundle root, the same for all processes of one app.
    public let id: String
    public let nome: String
    public init(id: String, nome: String) { self.id = id; self.nome = nome }
}

public enum EventoChiamata: Equatable, Sendable {
    case iniziata(Chiamata)
    /// Microphone closed for a while, but the app is still playing sound.
    case forseFinita(Chiamata)
    case finita(Chiamata)
}

/// Meeting state as seen by the interface.
public enum StatoRiunioni: Equatable, Sendable {
    case nessuna
    /// There's a call: record it?
    case chiede(Chiamata)
    case avvio
    case registra(Riunione)
    /// Recording, but the call seems to be over: stop?
    case chiedeFine(Riunione)
    case chiude
}

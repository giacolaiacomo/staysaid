import Foundation
import Observation
import Synchronization

public enum Traccia: String, Codable, CaseIterable, Sendable { case microfono, sistema }

public enum StatoRiunione: String, Codable, Sendable { case inCorso, completa, interrotta }

public struct Riunione: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let inizio: Date
    /// Nome dell'app della chiamata; nil se avviata a mano.
    public let app: String?
    public var durata: TimeInterval
    public var stato: StatoRiunione
    /// Nil nelle riunioni salvate prima della trascrizione: vale `daFare`.
    public var trascrizione: StatoTrascrizione?
    /// Percorso del file Markdown.
    public var testo: String?
    public var erroreTrascrizione: String?
    /// Vera se l'audio viene da un file importato e non da una registrazione di Voce. Nil nelle riunioni registrate.
    public var importata: Bool?
    /// Momenti segnati durante la registrazione, in secondi dall'inizio. Nil se nessuno.
    public var segni: [TimeInterval]?
    /// Tratti in pausa, in secondi dall'inizio: le tracce li hanno in silenzio. Nil se nessuno.
    public var pause: [Pausa]?
    /// Nome dato dalla persona o preso dal calendario. Nil finche' nessuno glielo da'.
    public var nome: String?
    /// Nomi veri delle persone, per numero («1» per Persona 1): arrivano da fuori, con un esito. Nil se nessuno.
    public var persone: [String: String]?
    /// Versione dell'ultimo esito applicato.
    public var versioneEsito: Int?
    public init(id: UUID = UUID(), inizio: Date, app: String?, durata: TimeInterval = 0, stato: StatoRiunione = .inCorso) {
        self.id = id; self.inizio = inizio; self.app = app; self.durata = durata; self.stato = stato
    }

    /// Codice stabile della riunione, scritto nel testo: le prime otto cifre dell'identificativo.
    public var codice: String { String(id.uuidString.prefix(8)).lowercased() }

    /// Il nome, oppure cio' che si sa della riunione: «Audio importato», l'app della chiamata, «Riunione».
    public var titolo: String {
        if let nome { return nome }
        if importata == true { return "Audio importato" }
        return app ?? "Riunione"
    }

    /// Un nome come si salva: senza caratteri di controllo e a capo, senza spazi ai bordi, al massimo 80 caratteri.
    /// Nil se non resta niente.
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

/// Cio' che un altro programma ha ricavato dal testo di una riunione: un titolo e i nomi veri delle persone.
public struct EsitoRiunione: Codable, Equatable, Sendable {
    /// Il codice scritto nel testo.
    public let riunione: String
    /// Cresce a ogni correzione: un esito gia' applicato o piu' vecchio si ignora.
    public let versione: Int
    public let titolo: String?
    /// Da numero della persona («1») a nome. Solo i riconoscimenti sicuri.
    public let persone: [String: String]?
    public init(riunione: String, versione: Int, titolo: String? = nil, persone: [String: String]? = nil) {
        self.riunione = riunione; self.versione = versione; self.titolo = titolo; self.persone = persone
    }

    /// Le persone come si salvano: numero valido e nome pulito, senza i segni che romperebbero il grassetto.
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

/// Passa tra il coordinatore e i registratori mentre registrano: la pausa in un verso, il volume nell'altro.
/// Si legge e si scrive da qualsiasi thread.
public final class ControlloTracce: Sendable {
    private let pausa = Atomic<Bool>(false)
    private let livelloMicrofono = Atomic<UInt32>(0)
    private let livelloSistema = Atomic<UInt32>(0)
    private let livelloNonScritto = Atomic<UInt32>(0)

    public init() {}

    /// 0...1, di cio' che il microfono sente mentre la chiamata risulta in muto e sul disco va silenzio.
    /// Serve solo ad accorgersi di un muto letto male: non si salva.
    public var livelloInMuto: Float { Float(bitPattern: livelloNonScritto.load(ordering: .relaxed)) }

    func misuraInMuto<C: Collection>(_ campioni: C) where C.Element == Int16 {
        livelloNonScritto.store(Self.valore(campioni).bitPattern, ordering: .relaxed)
    }

    /// RMS in dBFS, da -50 (0) a 0 (1).
    static func valore<C: Collection>(_ campioni: C) -> Float where C.Element == Int16 {
        guard !campioni.isEmpty else { return 0 }
        var somma: Double = 0
        for c in campioni { let v = Double(c); somma += v * v }
        let rms = (somma / Double(campioni.count)).squareRoot() / 32_768
        let db = rms > 0 ? 20 * log10(rms) : -100
        return Float(min(max((db + 50) / 50, 0), 1))
    }

    /// In pausa le tracce scrivono silenzio: il tempo scorre, la voce non arriva al disco.
    public var inPausa: Bool { pausa.load(ordering: .relaxed) }
    public func imposta(pausa valore: Bool) { pausa.store(valore, ordering: .relaxed) }

    /// 0...1, di cio' che la traccia ha appena scritto sul disco.
    public func livello(_ traccia: Traccia) -> Float {
        let bit = traccia == .microfono ? livelloMicrofono.load(ordering: .relaxed) : livelloSistema.load(ordering: .relaxed)
        return Float(bitPattern: bit)
    }

    /// Misura un tratto scritto: RMS in dBFS, da -50 (0) a 0 (1).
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

/// Istante zero comune alle due tracce, nell'orologio `mach_absolute_time`.
public struct OrigineTempo: Equatable, Sendable {
    public let host: UInt64
    public init(host: UInt64 = mach_absolute_time()) { self.host = host }

    private static let nanoPerTick: Double = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom)
    }()

    /// Secondi dall'origine; negativi se `host` viene prima.
    public func secondi(a host: UInt64) -> TimeInterval {
        let ticks = host >= self.host ? Double(host - self.host) : -Double(self.host - host)
        return ticks * Self.nanoPerTick / 1e9
    }
}

public enum EventoTraccia: Equatable, Sendable {
    /// Nessun suono per il tempo massimo. Una volta per ogni periodo muto.
    case muta
    /// La cattura si e' fermata e si sta riprovando ad agganciarla.
    case persa
    /// La cattura e' ripartita dopo `persa`.
    case ripresa
    /// Il file non si scrive piu' (disco pieno o altro). Una volta sola.
    case scritturaFallita
}

/// Registra una traccia di una riunione. Dopo `avvia` non si arrende mai da solo: riprova finche' arriva `ferma`.
public protocol RegistratoreTraccia: Sendable {
    /// WAV 16 kHz mono 16 bit allineato a `origine`. Gli eventi arrivano da un thread qualsiasi.
    func avvia(su file: URL, origine: OrigineTempo, suEvento: @escaping @Sendable (EventoTraccia) -> Void) async throws
    /// Riempie di silenzio fino a `host`, chiude il file e restituisce la durata scritta. Senza `avvia` restituisce 0.
    func ferma(a host: UInt64) async -> TimeInterval
}

/// Un'app che sta usando microfono e uscita audio insieme.
public struct Chiamata: Equatable, Sendable {
    /// Radice del bundle, uguale per tutti i processi della stessa app.
    public let id: String
    public let nome: String
    public init(id: String, nome: String) { self.id = id; self.nome = nome }
}

public enum EventoChiamata: Equatable, Sendable {
    case iniziata(Chiamata)
    /// Microfono chiuso da un po', ma l'app suona ancora.
    case forseFinita(Chiamata)
    case finita(Chiamata)
}

/// Stato delle riunioni visto dall'interfaccia.
public enum StatoRiunioni: Equatable, Sendable {
    case nessuna
    /// C'e' una chiamata: registrare?
    case chiede(Chiamata)
    case avvio
    case registra(Riunione)
    /// Sta registrando, ma la chiamata sembra finita: fermare?
    case chiedeFine(Riunione)
    case chiude
}

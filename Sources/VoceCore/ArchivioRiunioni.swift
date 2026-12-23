import Foundation

public enum ErroreArchivioRiunioni: Error, Equatable, Sendable {
    case riunioneSconosciuta
    /// A meeting that is recording can't be deleted.
    case riunioneInCorso
}

/// One folder per meeting, with `riunione.json`, `microfono.wav` and `sistema.wav` (or their `.m4a` after compression).
public actor ArchivioRiunioni {
    private struct Voce {
        var riunione: Riunione
        let cartella: URL
    }

    private let cartella: URL
    private let spostaNelCestino: @Sendable (URL) throws -> Void
    private var voci: [UUID: Voce]

    private static let nomeJSON = "riunione.json"

    public init(cartella: URL) throws {
        try self.init(cartella: cartella, spostaNelCestino: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
    }

    /// `spostaNelCestino` is replaceable because tests must not touch the real Trash.
    init(cartella: URL, spostaNelCestino: @escaping @Sendable (URL) throws -> Void) throws {
        let fm = FileManager.default
        let riservato: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: cartella, withIntermediateDirectories: true, attributes: riservato)
        try fm.setAttributes(riservato, ofItemAtPath: cartella.path)
        self.cartella = cartella
        self.spostaNelCestino = spostaNelCestino

        var trovate: [UUID: Voce] = [:]
        let sottocartelle = try fm.contentsOfDirectory(at: cartella, includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey])
        for url in sottocartelle {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let riunione = Self.leggi(cartella: url) else { continue }
            trovate[riunione.id] = Voce(riunione: riunione, cartella: url)
        }
        self.voci = trovate
    }

    public func crea(app: String?, inizio: Date, importata: Bool = false) throws -> Riunione {
        var riunione = Riunione(inizio: inizio, app: app)
        if importata { riunione.importata = true }
        let dir = cartella.appendingPathComponent(Self.nomeCartella(per: riunione), isDirectory: true)
        let fm = FileManager.default
        let riservato: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: riservato)
        do {
            try fm.setAttributes(riservato, ofItemAtPath: dir.path)
            try Self.salva(riunione, in: dir)
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
        voci[riunione.id] = Voce(riunione: riunione, cartella: dir)
        return riunione
    }

    public func file(per id: UUID, traccia: Traccia) -> URL {
        cartella(per: id).appendingPathComponent("\(traccia.rawValue).wav")
    }

    /// For an unknown id returns a path inside the store that doesn't exist.
    public func cartella(per id: UUID) -> URL {
        voci[id]?.cartella ?? cartella.appendingPathComponent("sconosciuta-\(id.uuidString)", isDirectory: true)
    }

    public func chiudi(_ id: UUID, durata: TimeInterval) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.durata = durata
        voce.riunione.stato = .completa
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Newest first.
    public func riunioni() -> [Riunione] {
        voci.values.map(\.riunione).sorted { $0.inizio > $1.inizio }
    }

    /// Moves the folder to the Trash. If the Trash doesn't respond the error propagates and nothing changes.
    public func elimina(_ id: UUID) throws {
        guard let voce = voci[id] else { return }
        guard voce.riunione.stato != .inCorso else { throw ErroreArchivioRiunioni.riunioneInCorso }
        try spostaNelCestino(voce.cartella)
        voci[id] = nil
    }

    /// Adds a marked moment, in seconds from the start. Unknown id: error.
    public func aggiungiSegno(_ id: UUID, secondi: TimeInterval) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.segni = (voce.riunione.segni ?? []) + [secondi]
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Adds a paused stretch. Unknown id: error.
    public func aggiungiPausa(_ id: UUID, _ pausa: Pausa) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.pause = (voce.riunione.pause ?? []) + [pausa]
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Saves the name, already cleaned; nil removes it. Unknown id: error.
    public func rinomina(_ id: UUID, nome: String?) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.nome = nome
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Saves the people's names and the version of the outcome they come from. Unknown id: error.
    public func registraEsito(_ id: UUID, persone: [String: String], versione: Int) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.persone = persone.isEmpty ? nil : persone
        voce.riunione.versioneEsito = versione
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// The text has moved: saves the new path without touching the rest. Unknown id: error.
    public func spostaTesto(_ id: UUID, testo: String) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.testo = testo
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Removes the folder without going through the Trash, even if the meeting is in progress.
    /// Only for a failed import: it holds just the converted copy, the original stays where it was.
    public func rimuovi(_ id: UUID) {
        guard let voce = voci[id] else { return }
        try? FileManager.default.removeItem(at: voce.cartella)
        voci[id] = nil
    }

    /// Saves the outcome and the transcript path. Unknown id: error.
    /// A nil `errore` clears the error; a nil `testo` keeps the existing path. If saving fails nothing changes.
    public func aggiorna(_ id: UUID, trascrizione: StatoTrascrizione, testo: String? = nil, errore: String? = nil) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.trascrizione = trascrizione
        if let testo { voce.riunione.testo = testo }
        voce.riunione.erroreTrascrizione = errore
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// A track's audio as it is on disk now: WAV, or m4a after compression. Nil if missing.
    public func audio(per id: UUID, traccia: Traccia) -> URL? {
        let dir = cartella(per: id)
        let wav = dir.appendingPathComponent("\(traccia.rawValue).wav")
        if Self.haCampioni(wav) { return wav }
        let m4a = Self.m4a(in: dir, traccia: traccia)
        return Self.eUnFile(m4a) ? m4a : nil
    }
    /// Bytes used by all meetings.
    public func spazio() -> Int64 {
        voci.values.reduce(0) { $0 + Self.byteAllocati(in: $1.cartella) }
    }

    /// Free bytes on the store's disk.
    public func libero() -> Int64 {
        // New URL on every read: a URL already used caches the values and doesn't see the disk filling up.
        let url = URL(fileURLWithPath: cartella.path, isDirectory: true)
        let valori = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return valori?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    // MARK: - Disk

    /// `yyyy-MM-dd HH.mm <first 8 digits of the id>`, in the local time zone.
    private static func nomeCartella(per riunione: Riunione) -> String {
        let formato = DateFormatter()
        formato.calendar = Calendar(identifier: .gregorian)
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = .current
        formato.dateFormat = "yyyy-MM-dd HH.mm"
        return "\(formato.string(from: riunione.inizio)) \(riunione.id.uuidString.prefix(8))"
    }

    private static func salva(_ riunione: Riunione, in dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let url = dir.appendingPathComponent(nomeJSON)
        try encoder.encode(riunione).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func byteAllocati(in dir: URL) -> Int64 {
        let chiavi: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let giro = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: chiavi) else { return 0 }
        var somma: Int64 = 0
        for caso in giro {
            guard let url = caso as? URL, let v = try? url.resourceValues(forKeys: Set(chiavi)) else { continue }
            somma += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        return somma
    }

    /// Repairs the WAVs present. Returns how many there were and the longest duration among the repaired ones.
    private static func ripara(in dir: URL) -> (presenti: Int, durata: TimeInterval?) {
        var presenti = 0
        var durata: TimeInterval?
        for traccia in Traccia.allCases {
            let url = dir.appendingPathComponent("\(traccia.rawValue).wav")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            presenti += 1
            // A WAV that can't be repaired doesn't stop the other one and isn't touched further.
            if let d = try? ScrittoreWAV.ripara(url) { durata = max(durata ?? 0, d) }
        }
        return (presenti, durata)
    }

    private static func m4a(in dir: URL, traccia: Traccia) -> URL {
        dir.appendingPathComponent("\(traccia.rawValue).m4a")
    }

    private static func eUnFile(_ url: URL) -> Bool {
        var eCartella: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &eCartella) && !eCartella.boolValue
    }

    /// A WAV with only the header (44 bytes or less) counts as missing.
    private static func haCampioni(_ wav: URL) -> Bool {
        guard eUnFile(wav), let attributi = try? FileManager.default.attributesOfItem(atPath: wav.path),
              let taglia = (attributi[.size] as? NSNumber)?.int64Value else { return false }
        return taglia > Int64(ScrittoreWAV.byteIntestazione)
    }

    /// Longest duration among the m4a files of tracks that have no WAV with samples.
    private static func durataM4A(in dir: URL) -> TimeInterval? {
        var durata: TimeInterval?
        for traccia in Traccia.allCases where !haCampioni(dir.appendingPathComponent("\(traccia.rawValue).wav")) {
            let url = m4a(in: dir, traccia: traccia)
            guard eUnFile(url), let d = AudioCompresso.durata(m4a: url) else { continue }
            durata = max(durata ?? 0, d)
        }
        return durata
    }

    /// Reads a subfolder. nil if it isn't a meeting. Doesn't throw: a problem here must not stop the others.
    private static func leggi(cartella dir: URL) -> Riunione? {
        let fm = FileManager.default
        let json = dir.appendingPathComponent(nomeJSON)
        let haJSON = fm.fileExists(atPath: json.path)

        if haJSON, let dati = try? Data(contentsOf: json), var riunione = try? JSONDecoder().decode(Riunione.self, from: dati) {
            var cambiata = false
            if riunione.stato == .inCorso {
                // The app died while recording.
                let esito = ripara(in: dir)
                if let d = esito.durata { riunione.durata = d }
                riunione.stato = .interrotta
                cambiata = true
            }
            if riunione.trascrizione == .inCorso {
                // The app died while transcribing: redo it.
                riunione.trascrizione = .daFare
                cambiata = true
            }
            if cambiata { try? salva(riunione, in: dir) }
            return riunione
        }

        // Missing or unreadable JSON: if there's no audio, WAV or m4a, there's nothing to save.
        let haAudio = Traccia.allCases.contains { traccia in
            fm.fileExists(atPath: dir.appendingPathComponent("\(traccia.rawValue).wav").path)
                || eUnFile(m4a(in: dir, traccia: traccia))
        }
        guard haAudio else { return nil }
        let esito = ripara(in: dir)
        let durata = [esito.durata, durataM4A(in: dir)].compactMap { $0 }.max() ?? 0
        let creata = (try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
        let riunione = Riunione(inizio: creata, app: nil, durata: durata, stato: .interrotta)

        if haJSON {
            // Keep the broken JSON; if it can't be set aside, don't overwrite it.
            let marca = Int(Date().timeIntervalSince1970)
            var destinazione = dir.appendingPathComponent("\(nomeJSON).rotto-\(marca)")
            var n = 1
            while fm.fileExists(atPath: destinazione.path) {
                destinazione = dir.appendingPathComponent("\(nomeJSON).rotto-\(marca)-\(n)")
                n += 1
            }
            guard (try? fm.moveItem(at: json, to: destinazione)) != nil else { return riunione }
        }
        try? salva(riunione, in: dir)
        return riunione
    }
}

import Foundation

public enum ErroreArchivioRiunioni: Error, Equatable, Sendable {
    case riunioneSconosciuta
    /// Una riunione che sta registrando non si elimina.
    case riunioneInCorso
}

/// Una cartella per riunione, con `riunione.json`, `microfono.wav` e `sistema.wav` (o i loro `.m4a` dopo la compressione).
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

    /// `spostaNelCestino` e' sostituibile perche' i test non devono toccare il Cestino vero.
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

    /// Per un id sconosciuto restituisce un percorso dentro l'archivio che non esiste.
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

    /// Dalla piu' recente.
    public func riunioni() -> [Riunione] {
        voci.values.map(\.riunione).sorted { $0.inizio > $1.inizio }
    }

    /// Sposta la cartella nel Cestino. Se il Cestino non risponde l'errore sale e non cambia niente.
    public func elimina(_ id: UUID) throws {
        guard let voce = voci[id] else { return }
        guard voce.riunione.stato != .inCorso else { throw ErroreArchivioRiunioni.riunioneInCorso }
        try spostaNelCestino(voce.cartella)
        voci[id] = nil
    }

    /// Aggiunge un momento segnato, in secondi dall'inizio. Id sconosciuto: errore.
    public func aggiungiSegno(_ id: UUID, secondi: TimeInterval) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.segni = (voce.riunione.segni ?? []) + [secondi]
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Aggiunge un tratto in pausa. Id sconosciuto: errore.
    public func aggiungiPausa(_ id: UUID, _ pausa: Pausa) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.pause = (voce.riunione.pause ?? []) + [pausa]
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Salva il nome, gia' pulito; nil lo toglie. Id sconosciuto: errore.
    public func rinomina(_ id: UUID, nome: String?) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.nome = nome
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Salva i nomi delle persone e la versione dell'esito da cui vengono. Id sconosciuto: errore.
    public func registraEsito(_ id: UUID, persone: [String: String], versione: Int) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.persone = persone.isEmpty ? nil : persone
        voce.riunione.versioneEsito = versione
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Il testo ha cambiato posto: salva il percorso nuovo senza toccare il resto. Id sconosciuto: errore.
    public func spostaTesto(_ id: UUID, testo: String) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.testo = testo
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// Toglie la cartella senza passare dal Cestino, anche se la riunione e' in corso.
    /// Solo per un'importazione non riuscita: dentro c'e' solo la copia convertita, l'originale resta dov'era.
    public func rimuovi(_ id: UUID) {
        guard let voce = voci[id] else { return }
        try? FileManager.default.removeItem(at: voce.cartella)
        voci[id] = nil
    }

    /// Salva esito e percorso della trascrizione. Id sconosciuto: errore.
    /// `errore` nil azzera l'errore; `testo` nil conserva il percorso che c'era. Se il salvataggio fallisce non cambia niente.
    public func aggiorna(_ id: UUID, trascrizione: StatoTrascrizione, testo: String? = nil, errore: String? = nil) throws {
        guard var voce = voci[id] else { throw ErroreArchivioRiunioni.riunioneSconosciuta }
        voce.riunione.trascrizione = trascrizione
        if let testo { voce.riunione.testo = testo }
        voce.riunione.erroreTrascrizione = errore
        try Self.salva(voce.riunione, in: voce.cartella)
        voci[id] = voce
    }

    /// L'audio di una traccia com'e' adesso sul disco: WAV, oppure m4a dopo la compressione. Nil se manca.
    public func audio(per id: UUID, traccia: Traccia) -> URL? {
        let dir = cartella(per: id)
        let wav = dir.appendingPathComponent("\(traccia.rawValue).wav")
        if Self.haCampioni(wav) { return wav }
        let m4a = Self.m4a(in: dir, traccia: traccia)
        return Self.eUnFile(m4a) ? m4a : nil
    }
    /// Byte occupati da tutte le riunioni.
    public func spazio() -> Int64 {
        voci.values.reduce(0) { $0 + Self.byteAllocati(in: $1.cartella) }
    }

    /// Byte liberi sul disco dell'archivio.
    public func libero() -> Int64 {
        // URL nuova a ogni lettura: una URL gia' usata tiene in cache i valori e non vede il disco che si riempie.
        let url = URL(fileURLWithPath: cartella.path, isDirectory: true)
        let valori = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return valori?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    // MARK: - Disco

    /// `yyyy-MM-dd HH.mm <prime 8 cifre dell'id>`, nel fuso locale.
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

    /// Ripara i WAV presenti. Restituisce quanti ce n'erano e la durata piu' lunga tra quelli riparati.
    private static func ripara(in dir: URL) -> (presenti: Int, durata: TimeInterval?) {
        var presenti = 0
        var durata: TimeInterval?
        for traccia in Traccia.allCases {
            let url = dir.appendingPathComponent("\(traccia.rawValue).wav")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            presenti += 1
            // Un WAV che non si ripara non ferma l'altro e non viene toccato oltre.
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

    /// Un WAV con la sola intestazione (44 byte o meno) conta come mancante.
    private static func haCampioni(_ wav: URL) -> Bool {
        guard eUnFile(wav), let attributi = try? FileManager.default.attributesOfItem(atPath: wav.path),
              let taglia = (attributi[.size] as? NSNumber)?.int64Value else { return false }
        return taglia > Int64(ScrittoreWAV.byteIntestazione)
    }

    /// Durata piu' lunga tra gli m4a delle tracce che non hanno un WAV con campioni.
    private static func durataM4A(in dir: URL) -> TimeInterval? {
        var durata: TimeInterval?
        for traccia in Traccia.allCases where !haCampioni(dir.appendingPathComponent("\(traccia.rawValue).wav")) {
            let url = m4a(in: dir, traccia: traccia)
            guard eUnFile(url), let d = AudioCompresso.durata(m4a: url) else { continue }
            durata = max(durata ?? 0, d)
        }
        return durata
    }

    /// Legge una sottocartella. nil se non e' una riunione. Non lancia: un problema qui non deve fermare le altre.
    private static func leggi(cartella dir: URL) -> Riunione? {
        let fm = FileManager.default
        let json = dir.appendingPathComponent(nomeJSON)
        let haJSON = fm.fileExists(atPath: json.path)

        if haJSON, let dati = try? Data(contentsOf: json), var riunione = try? JSONDecoder().decode(Riunione.self, from: dati) {
            var cambiata = false
            if riunione.stato == .inCorso {
                // L'app e' morta mentre registrava.
                let esito = ripara(in: dir)
                if let d = esito.durata { riunione.durata = d }
                riunione.stato = .interrotta
                cambiata = true
            }
            if riunione.trascrizione == .inCorso {
                // L'app e' morta mentre trascriveva: si rifa'.
                riunione.trascrizione = .daFare
                cambiata = true
            }
            if cambiata { try? salva(riunione, in: dir) }
            return riunione
        }

        // JSON mancante o illeggibile: se non c'e' audio, WAV o m4a, non c'e' niente da salvare.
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
            // Il JSON rotto si conserva; se non si riesce a metterlo da parte non lo si sovrascrive.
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

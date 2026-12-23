import Foundation

public struct VoceDizionario: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var sentito: String
    public var scritto: String
    public init(sentito: String, scritto: String) { self.sentito = sentito; self.scritto = scritto }
}

public struct Dizionario: Sendable {
    public var voci: [VoceDizionario]
    public init(voci: [VoceDizionario]) { self.voci = voci }

    /// Replaces `sentito` with `scritto` on whole words, ignoring case.
    /// A single pass: the result of a replacement is not replaced again.
    public func applica(a testo: String) -> String {
        struct Termine { let pattern: String; let lunghezza: Int; let scritto: String; let ordine: Int }
        let confine = #"[\p{L}\p{N}\p{M}_]"#

        var termini: [Termine] = []
        for (ordine, voce) in voci.enumerated() {
            let parti = voce.sentito.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard let prima = parti.first?.first, let ultima = parti.last?.last else { continue }
            var pattern = parti.map { Self.pattern(per: $0, solo: parti.count == 1) }.joined(separator: #"\s+"#)
            // The boundary applies only where the term starts or ends with a letter or digit.
            if prima.isLetter || prima.isNumber { pattern = "(?<!\(confine))" + pattern }
            if ultima.isLetter || ultima.isNumber { pattern += "(?!\(confine))" }
            termini.append(Termine(pattern: pattern, lunghezza: parti.joined(separator: " ").count, scritto: voce.scritto, ordine: ordine))
        }
        guard !termini.isEmpty, !testo.isEmpty else { return testo }

        // Longer terms first; ties keep the dictionary order.
        termini.sort { $0.lunghezza != $1.lunghezza ? $0.lunghezza > $1.lunghezza : $0.ordine < $1.ordine }
        let complessivo = termini.map { "(" + $0.pattern + ")" }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: complessivo, options: [.caseInsensitive]) else { return testo }

        let ns = testo as NSString
        var risultato = ""
        var cursore = 0
        for m in regex.matches(in: testo, range: NSRange(location: 0, length: ns.length)) {
            guard let gruppo = (1...termini.count).first(where: { m.range(at: $0).location != NSNotFound }) else { continue }
            risultato += ns.substring(with: NSRange(location: cursore, length: m.range.location - cursore))
            risultato += termini[gruppo - 1].scritto
            cursore = m.range.location + m.range.length
        }
        risultato += ns.substring(from: cursore)
        return risultato
    }

    /// A single word of at least five letters also matches when split, and with i, j and y swapped:
    /// «Inaya» also catches «Inaia» and «in aia». The others match as written.
    private static func pattern(per parola: String, solo: Bool) -> String {
        guard solo, parola.count >= 5, parola.allSatisfy(\.isLetter) else {
            return NSRegularExpression.escapedPattern(for: parola)
        }
        return parola.map { "ijy".contains($0.lowercased()) ? "[ijy]" : NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: #"[ \u00A0]?"#)
    }
}

/// History, dictionary and dictation audio in one folder.
public actor Archivio {
    private let cartella: URL
    private let cartellaAudio: URL
    private var elenco: [Dettatura]
    private var vociDizionario: [VoceDizionario]
    private var vociRapide: [TestoRapido]

    private static let nomeDettature = "dettature.json"
    private static let nomeDizionario = "dizionario.json"

    public init(cartella: URL) throws {
        let fm = FileManager.default
        let audio = cartella.appendingPathComponent("audio", isDirectory: true)
        let riservato: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        for url in [cartella, audio] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: riservato)
            try fm.setAttributes(riservato, ofItemAtPath: url.path)
        }
        self.cartella = cartella
        self.cartellaAudio = audio
        self.elenco = try Self.carica([Dettatura].self, nome: Self.nomeDettature, in: cartella) ?? []
        self.vociDizionario = try Self.carica([VoceDizionario].self, nome: Self.nomeDizionario, in: cartella) ?? []
        self.vociRapide = try Self.carica([TestoRapido].self, nome: TestiRapidi.nomeFile, in: cartella) ?? []
        let orfani = Self.orfani(in: audio, noti: Set(elenco.map(\.id)))
        if !orfani.isEmpty {
            elenco += orfani
            let dati = try JSONEncoder().encode(elenco)
            let url = cartella.appendingPathComponent(Self.nomeDettature)
            try dati.write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// Audio with no entry in the list: the app died while recording. The store opens before any recording, so none is in progress.
    private static func orfani(in cartella: URL, noti: Set<UUID>) -> [Dettatura] {
        let chiavi: Set<URLResourceKey> = [.fileSizeKey, .creationDateKey]
        let file = (try? FileManager.default.contentsOfDirectory(at: cartella, includingPropertiesForKeys: Array(chiavi))) ?? []
        return file.compactMap { url in
            guard url.pathExtension == "wav", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  !noti.contains(id), let v = try? url.resourceValues(forKeys: chiavi) else { return nil }
            let durata = Double(max(0, (v.fileSize ?? 0) - 44)) / 32_000
            guard durata >= 0.3 else { return nil }
            return Dettatura(id: id, data: v.creationDate ?? Date(), durata: durata, audio: url.path,
                             errore: "Dettatura interrotta: premi Riprova")
        }
    }

    public func fileAudio(per id: UUID) -> URL {
        cartellaAudio.appendingPathComponent("\(id.uuidString).wav")
    }

    public func salva(_ dettatura: Dettatura) throws {
        var nuovo = elenco
        if let i = nuovo.firstIndex(where: { $0.id == dettatura.id }) { nuovo[i] = dettatura } else { nuovo.append(dettatura) }
        try scrivi(nuovo, nome: Self.nomeDettature)
        elenco = nuovo
    }

    /// Newest first.
    public func dettature() -> [Dettatura] {
        elenco.sorted { $0.data > $1.data }
    }

    public func elimina(_ id: UUID) throws {
        guard let dettatura = elenco.first(where: { $0.id == id }) else { return }
        let nuovo = elenco.filter { $0.id != id }
        try scrivi(nuovo, nome: Self.nomeDettature)
        elenco = nuovo
        rimuoviAudio(di: dettatura)
    }

    public func dizionario() -> Dizionario { Dizionario(voci: vociDizionario) }

    /// Quick texts, kept in their own file next to the dictionary.
    public func testiRapidi() -> [TestoRapido] { vociRapide }

    public func salva(testiRapidi: [TestoRapido]) throws {
        try scrivi(testiRapidi, nome: TestiRapidi.nomeFile)
        vociRapide = testiRapidi
    }

    public func salva(_ dizionario: Dizionario) throws {
        try scrivi(dizionario.voci, nome: Self.nomeDizionario)
        vociDizionario = dizionario.voci
    }

    /// Deletes the audio of dictations with text older than `giorni`; the text stays.
    @discardableResult public func pulisciAudio(oltre giorni: Int = 7, adesso: Date = Date()) throws -> Int {
        let limite = adesso.addingTimeInterval(-Double(giorni) * 86_400)
        var nuovo = elenco
        var puliti: [Dettatura] = []
        for i in nuovo.indices {
            let d = nuovo[i]
            guard d.data < limite, let testo = d.testo, !testo.isEmpty else { continue }
            let esisteva = FileManager.default.fileExists(atPath: fileAudio(per: d.id).path)
            guard d.audio != nil || esisteva else { continue }
            puliti.append(d)
            nuovo[i].audio = nil
        }
        guard !puliti.isEmpty else { return 0 }
        try scrivi(nuovo, nome: Self.nomeDettature)
        elenco = nuovo
        // The JSON is already updated: if a file can't be deleted, only an orphan is left.
        for d in puliti { rimuoviAudio(di: d) }
        return puliti.count
    }

    // MARK: - Disk

    private func rimuoviAudio(di dettatura: Dettatura) {
        let fm = FileManager.default
        var file = [fileAudio(per: dettatura.id)]
        // The `audio` field counts only if it points inside our audio folder.
        if let percorso = dettatura.audio {
            let candidato = URL(fileURLWithPath: percorso).standardizedFileURL
            if candidato.path.hasPrefix(cartellaAudio.standardizedFileURL.path + "/") { file.append(candidato) }
        }
        for url in file { try? fm.removeItem(at: url) }
    }

    private func scrivi<T: Encodable>(_ valore: T, nome: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let dati = try encoder.encode(valore)
        let url = cartella.appendingPathComponent(nome)
        try dati.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Reads a JSON file; if unreadable, sets it aside as `<nome>.rotto-<timestamp>` and starts over empty.
    private static func carica<T: Decodable>(_ tipo: T.Type, nome: String, in cartella: URL) throws -> T? {
        let fm = FileManager.default
        let url = cartella.appendingPathComponent(nome)
        guard fm.fileExists(atPath: url.path) else { return nil }
        let dati = try Data(contentsOf: url)
        if let valore = try? JSONDecoder().decode(T.self, from: dati) { return valore }

        let marca = Int(Date().timeIntervalSince1970)
        var destinazione = cartella.appendingPathComponent("\(nome).rotto-\(marca)")
        var n = 1
        while fm.fileExists(atPath: destinazione.path) {
            destinazione = cartella.appendingPathComponent("\(nome).rotto-\(marca)-\(n)")
            n += 1
        }
        try fm.moveItem(at: url, to: destinazione)
        return nil
    }
}

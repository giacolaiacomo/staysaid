import Foundation

/// Dove Staysaid tiene i suoi dati. `VOCELY_DATI` li porta altrove: serve alle anteprime e alle prove.
public enum CartellaDati {
    public static let url = ProcessInfo.processInfo.environment["VOCELY_DATI"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vocely", isDirectory: true)
    public static var riunioni: URL { url.appendingPathComponent("riunioni", isDirectory: true) }
}

/// Le riunioni lette dal disco senza toccare niente: per i programmi che girano accanto a Staysaid.
/// `ArchivioRiunioni` invece ripara e riscrive, e aperto mentre Staysaid registra rovinerebbe la riunione in corso.
public enum RiunioniInLettura {
    public static func tutte(in cartella: URL) -> [Riunione] {
        let fm = FileManager.default
        let dentro = (try? fm.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? []
        return dentro.compactMap { dir -> Riunione? in
            guard let dati = try? Data(contentsOf: dir.appendingPathComponent("riunione.json")) else { return nil }
            return try? JSONDecoder().decode(Riunione.self, from: dati)
        }
        .sorted { $0.inizio > $1.inizio }
    }
}

/// Il server MCP di Staysaid: fa leggere e cercare le riunioni a un assistente (Claude, ChatGPT, Cursor…) sullo stesso Mac.
/// Parla JSON-RPC, una riga per messaggio. Legge soltanto, e solo le riunioni gia' trascritte.
public struct ServerAssistenti: Sendable {
    let cartella: URL
    let versione: String

    public init(cartella: URL = CartellaDati.riunioni, versione: String) {
        self.cartella = cartella; self.versione = versione
    }

    /// La risposta a una riga ricevuta; nil per le notifiche, che non ne vogliono.
    public func rispondi(a riga: String) -> String? {
        guard let dati = riga.data(using: .utf8), let messaggio = try? JSONSerialization.jsonObject(with: dati) as? [String: Any] else {
            return Self.testo(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = messaggio["id"], !(id is NSNull) else { return nil }
        let parametri = messaggio["params"] as? [String: Any] ?? [:]
        var risposta: [String: Any] = ["jsonrpc": "2.0", "id": id]
        switch messaggio["method"] as? String {
        case "initialize":
            risposta["result"] = [
                "protocolVersion": parametri["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "vocely", "version": versione],
                "instructions": "Meeting transcripts recorded by Staysaid on this Mac, read-only. Each line has a timestamp and a speaker. Quote the timestamp when you cite something.",
            ] as [String: Any]
        case "ping":
            risposta["result"] = [String: Any]()
        case "tools/list":
            risposta["result"] = ["tools": Self.strumenti]
        case "tools/call":
            let argomenti = parametri["arguments"] as? [String: Any] ?? [:]
            let esito: (testo: String, errore: Bool)
            switch parametri["name"] as? String {
            case "list_meetings": esito = elenco(argomenti)
            case "read_meeting": esito = leggi(argomenti)
            case "search_meetings": esito = cerca(argomenti)
            default: esito = ("Unknown tool.", true)
            }
            risposta["result"] = ["content": [["type": "text", "text": esito.testo]], "isError": esito.errore] as [String: Any]
        default:
            risposta["error"] = ["code": -32601, "message": "Method not found"] as [String: Any]
        }
        return Self.testo(risposta)
    }

    // MARK: strumenti

    private static var strumenti: [[String: Any]] { [
        strumento("list_meetings", "List the meetings transcribed by Staysaid, newest first: code, date, title, duration and people.", [
            "query": ["type": "string", "description": "Only meetings whose title or people contain this text."],
            "since": ["type": "string", "description": "Only meetings on or after this day, YYYY-MM-DD."],
            "limit": ["type": "integer", "description": "How many, 30 by default."],
        ], richiesti: []),
        strumento("read_meeting", "Read the transcript of one meeting: one line per turn with [mm:ss] and the speaker.", [
            "meeting": ["type": "string", "description": "The meeting code from list_meetings or search_meetings."],
            "from_minute": ["type": "number", "description": "Start reading here. Optional."],
            "to_minute": ["type": "number", "description": "Stop reading here. Optional."],
        ], richiesti: ["meeting"]),
        strumento("search_meetings", "Find who said something and when, across all meetings. Case and accents are ignored.", [
            "query": ["type": "string", "description": "A word or a short phrase as it was said."],
            "limit": ["type": "integer", "description": "How many lines at most, 40 by default."],
        ], richiesti: ["query"]),
    ] }

    private static func strumento(_ nome: String, _ descrizione: String, _ campi: [String: Any], richiesti: [String]) -> [String: Any] {
        ["name": nome, "description": descrizione,
         "inputSchema": ["type": "object", "properties": campi, "required": richiesti] as [String: Any],
         "annotations": ["readOnlyHint": true]]
    }

    private var trascritte: [Riunione] {
        RiunioniInLettura.tutte(in: cartella).filter { $0.trascrizione == .fatta && $0.testo != nil }
    }

    private static func intestazione(_ r: Riunione) -> String {
        var pezzi = [r.codice, formato("yyyy-MM-dd HH:mm").string(from: r.inizio), r.titolo, "\(Int((r.durata / 60).rounded())) min"]
        if let persone = r.persone, !persone.isEmpty { pezzi.append(persone.values.sorted().joined(separator: ", ")) }
        return pezzi.joined(separator: " · ")
    }

    private func elenco(_ a: [String: Any]) -> (String, Bool) {
        var riunioni = trascritte
        if let q = (a["query"] as? String)?.trimmingCharacters(in: .whitespaces), !q.isEmpty {
            riunioni = riunioni.filter { r in
                ([r.titolo] + Array((r.persone ?? [:]).values)).contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
        }
        if let da = a["since"] as? String {
            guard let giorno = Self.formato("yyyy-MM-dd").date(from: da) else { return ("since must be YYYY-MM-DD.", true) }
            riunioni = riunioni.filter { $0.inizio >= giorno }
        }
        let limite = min(max(1, Self.intero(a["limit"]) ?? 30), 200)
        guard !riunioni.isEmpty else { return ("No meetings found.", false) }
        var righe = riunioni.prefix(limite).map(Self.intestazione)
        if riunioni.count > limite { righe.append("… and \(riunioni.count - limite) older meetings: raise limit or use since.") }
        return (righe.joined(separator: "\n"), false)
    }

    private func leggi(_ a: [String: Any]) -> (String, Bool) {
        guard let codice = (a["meeting"] as? String)?.lowercased(), let r = trascritte.first(where: { $0.codice == codice }) else {
            return ("No meeting with that code. Use list_meetings to see the codes.", true)
        }
        guard let percorso = r.testo, let contenuto = try? String(contentsOfFile: percorso, encoding: .utf8) else {
            return ("The transcript file of this meeting is missing.", true)
        }
        let da = (Self.numero(a["from_minute"]) ?? 0) * 60, a = Self.numero(a["to_minute"]).map { $0 * 60 } ?? .infinity
        let righe = TestoRiunione.leggi(contenuto).righe.filter { $0.chi != nil && $0.tempo >= da && $0.tempo <= a }
        guard !righe.isEmpty else { return (Self.intestazione(r) + "\n\nNo lines in that range.", false) }
        return (Self.intestazione(r) + "\n\n" + righe.map(Self.battuta).joined(separator: "\n"), false)
    }

    private func cerca(_ a: [String: Any]) -> (String, Bool) {
        guard let q = (a["query"] as? String)?.trimmingCharacters(in: .whitespaces), q.count >= 2 else { return ("query needs at least two characters.", true) }
        let limite = min(max(1, Self.intero(a["limit"]) ?? 40), 200)
        var righe: [String] = [], totale = 0
        for r in trascritte {
            guard let percorso = r.testo, let contenuto = try? String(contentsOfFile: percorso, encoding: .utf8) else { continue }
            let trovate = TestoRiunione.leggi(contenuto).righe.filter {
                $0.chi != nil && $0.testo.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            guard !trovate.isEmpty else { continue }
            totale += trovate.count
            let posto = limite - righe.count
            if posto > 1 { righe.append("## " + Self.intestazione(r)); righe += trovate.prefix(posto - 1).map(Self.battuta) }
        }
        guard totale > 0 else { return ("Nobody said that in the transcribed meetings.", false) }
        return ("\(totale) lines found.\n\n" + righe.joined(separator: "\n"), false)
    }

    /// Date nell'ora del Mac, scritte sempre allo stesso modo.
    private static func formato(_ schema: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = schema
        return f
    }

    private static func battuta(_ riga: TestoRiunione.Riga) -> String {
        let s = max(0, Int(riga.tempo))
        return String(format: "[%02d:%02d] ", s / 60, s % 60) + "\(riga.chi ?? ""): \(riga.testo)"
    }

    private static func numero(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
    private static func intero(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }

    private static func testo(_ oggetto: [String: Any]) -> String {
        let dati = (try? JSONSerialization.data(withJSONObject: oggetto, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: dati, as: UTF8.self)
    }
}

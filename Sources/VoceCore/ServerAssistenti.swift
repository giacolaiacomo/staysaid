import Foundation

/// Where Staysaid keeps its data. `STAYSAID_DATI` moves it elsewhere: used by previews and tests.
public enum CartellaDati {
    public static let url = ProcessInfo.processInfo.environment["STAYSAID_DATI"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Staysaid", isDirectory: true)
    public static var riunioni: URL { url.appendingPathComponent("riunioni", isDirectory: true) }
}

/// Meetings read from disk without touching anything: for programs running alongside Staysaid.
/// `ArchivioRiunioni` instead repairs and rewrites, and opening it while Staysaid records would ruin the meeting in progress.
public enum RiunioniInLettura {
    public static func tutte(in cartella: URL) -> [Riunione] {
        tutteConCartella(in: cartella).map { $0.riunione }
    }

    /// The same, each with the folder it was read from.
    public static func tutteConCartella(in cartella: URL) -> [(riunione: Riunione, cartella: URL)] {
        let fm = FileManager.default
        let dentro = (try? fm.contentsOfDirectory(at: cartella, includingPropertiesForKeys: nil)) ?? []
        return dentro.compactMap { dir -> (riunione: Riunione, cartella: URL)? in
            guard let dati = try? Data(contentsOf: dir.appendingPathComponent("riunione.json")),
                  let riunione = try? JSONDecoder().decode(Riunione.self, from: dati) else { return nil }
            return (riunione, dir)
        }
        .sorted { $0.riunione.inizio > $1.riunione.inizio }
    }
}

/// Staysaid's MCP server: lets an assistant (Claude, ChatGPT, Cursor…) on the same Mac read and search meetings.
/// Speaks JSON-RPC, one line per message. Reads only meetings already transcribed, and the only thing it writes is
/// a meeting's recap: `recap.json` in that meeting's folder.
public struct ServerAssistenti: Sendable {
    let cartella: URL
    let versione: String

    public init(cartella: URL = CartellaDati.riunioni, versione: String) {
        self.cartella = cartella; self.versione = versione
    }

    /// The reply to a received line; nil for notifications, which want none.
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
                "serverInfo": ["name": "staysaid", "version": versione],
                "instructions": "Meeting transcripts recorded by Staysaid on this Mac. Each line has a timestamp and a speaker. Quote the timestamp when you cite something. The only thing you can write is a meeting's recap, with save_recap.",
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
            case "save_recap": esito = salvaRecap(argomenti)
            default: esito = ("Unknown tool.", true)
            }
            risposta["result"] = ["content": [["type": "text", "text": esito.testo]], "isError": esito.errore] as [String: Any]
        default:
            risposta["error"] = ["code": -32601, "message": "Method not found"] as [String: Any]
        }
        return Self.testo(risposta)
    }

    // MARK: tools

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
        strumento("save_recap", "Save the recap of one meeting in Staysaid: key points, decisions, tasks and open questions, each with the time it was said. It replaces the recap the meeting already has. Read the transcript with read_meeting first and use its timestamps.", campiRecap,
                  richiesti: ["meeting", "points"], annotazioni: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true]),
    ] }

    private static var campiRecap: [String: Any] {
        let tipo: [String: Any] = ["type": "string", "enum": ["point", "decision", "task", "question"],
                                    "description": "What the point is. point: a key point of the discussion (a conclusion, a figure, a problem, a proposal)."]
        let punto: [String: Any] = [
            "type": "object",
            "properties": [
                "type": tipo,
                "text": campo("The point, in one sentence.", massimo: massimoTesto),
                "time": campo("When it was said, mm:ss or h:mm:ss, as in the timestamps of read_meeting."),
                "who": campo("Who will do the task, written as in the transcript. Only for tasks. Optional.", massimo: massimoNome),
            ],
            "required": ["type", "text", "time"],
        ]
        let punti: [String: Any] = [
            "type": "array", "items": punto, "maxItems": massimoPunti,
            "description": "The points of the recap. It can be empty when there is a summary.",
        ]
        return [
            "meeting": campo("The meeting code from list_meetings or search_meetings."),
            "points": punti,
            "summary": campo("A few sentences on top. Optional.", massimo: massimoRiassunto),
            "assistant": campo("Your name, for example Claude. Optional.", massimo: massimoNome),
        ]
    }

    private static func campo(_ descrizione: String, massimo: Int? = nil) -> [String: Any] {
        var campo: [String: Any] = ["type": "string", "description": descrizione]
        if let massimo { campo["maxLength"] = massimo }
        return campo
    }

    private static let massimoPunti = 200, massimoTesto = 500, massimoRiassunto = 2000, massimoNome = 80

    private static func strumento(_ nome: String, _ descrizione: String, _ campi: [String: Any], richiesti: [String],
                                  annotazioni: [String: Bool] = ["readOnlyHint": true]) -> [String: Any] {
        ["name": nome, "description": descrizione,
         "inputSchema": ["type": "object", "properties": campi, "required": richiesti] as [String: Any],
         "annotations": annotazioni]
    }

    private var trascritte: [Riunione] { trascritteConCartella.map { $0.riunione } }

    private var trascritteConCartella: [(riunione: Riunione, cartella: URL)] {
        RiunioniInLettura.tutteConCartella(in: cartella).filter { $0.riunione.trascrizione == .fatta && $0.riunione.testo != nil }
    }

    /// The transcribed meeting with the code in `meeting`, its folder and its transcript. The code is only compared, never put into a path.
    private func trova(_ a: [String: Any]) throws -> (riunione: Riunione, cartella: URL, contenuto: String) {
        guard let codice = (a["meeting"] as? String)?.lowercased(), let trovata = trascritteConCartella.first(where: { $0.riunione.codice == codice }) else {
            throw Rifiuto(frase: "No meeting with that code. Use list_meetings to see the codes.")
        }
        guard let percorso = trovata.riunione.testo, let contenuto = try? String(contentsOfFile: percorso, encoding: .utf8) else {
            throw Rifiuto(frase: "The transcript file of this meeting is missing.")
        }
        return (trovata.riunione, trovata.cartella, contenuto)
    }

    /// A request that can't be served; `frase` tells the assistant what to correct.
    private struct Rifiuto: Error { let frase: String }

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
        let r: Riunione, dir: URL, contenuto: String
        do { (r, dir, contenuto) = try trova(a) } catch { return ((error as? Rifiuto)?.frase ?? "The meeting could not be read.", true) }
        let da = (Self.numero(a["from_minute"]) ?? 0) * 60, fino = Self.numero(a["to_minute"]).map { $0 * 60 } ?? .infinity
        let testo = TestoRiunione.leggi(contenuto)
        var testa = Self.intestazione(r) + "\n\n"
        // The recap covers the whole meeting: it stays out of a partial read.
        if da <= 0, fino == .infinity, let recap = RecapRiunione.leggi(in: dir) { testa += Self.recap(recap, di: testo) + "\n\n" }
        let righe = testo.righe.filter { $0.chi != nil && $0.tempo >= da && $0.tempo <= fino }
        guard !righe.isEmpty else { return (testa + "No lines in that range.", false) }
        return (testa + righe.map(Self.battuta).joined(separator: "\n"), false)
    }

    /// The recap as text, with a note under the title when the transcript has changed since.
    private static func recap(_ recap: RecapRiunione, di testo: TestoRiunione) -> String {
        let scritto = recap.comeTesto(titoli: .inglese)
        guard recap.impronta != RecapRiunione.impronta(di: testo) else { return scritto }
        let titolo = TitoliRecap.inglese.recap
        return titolo + "\n(written before the transcript was last edited)" + String(scritto.dropFirst(titolo.count))
    }

    /// Everything is checked before writing: a refused recap leaves the one that was there.
    private func salvaRecap(_ a: [String: Any]) -> (String, Bool) {
        do {
            let (r, dir, contenuto) = try trova(a)
            let testo = TestoRiunione.leggi(contenuto)
            let punti = try Self.punti(a["points"], righe: testo.righe.filter { $0.chi != nil })
            let riassunto = try Self.frase(a["summary"], "summary", massimo: Self.massimoRiassunto)
            let assistente = try Self.frase(a["assistant"], "assistant", massimo: Self.massimoNome)
            guard !punti.isEmpty || riassunto != nil else { throw Rifiuto(frase: "points is empty: add at least one point, or a summary.") }
            try RecapRiunione(autore: .assistente(nome: assistente), punti: punti, riassunto: riassunto, impronta: RecapRiunione.impronta(di: testo))
                .scrivi(in: dir)
            SegnaleRecap.manda(r.id)
            return ("Recap saved for \(Self.intestazione(r)): \(punti.count) \(punti.count == 1 ? "point" : "points")" + (riassunto == nil ? "." : ", with a summary."), false)
        } catch {
            return ((error as? Rifiuto)?.frase ?? "The recap could not be saved.", true)
        }
    }

    /// The points as sent by the assistant, each tied to the spoken line it comes from. `righe` are the spoken lines only.
    private static func punti(_ v: Any?, righe: [TestoRiunione.Riga]) throws -> [PuntoRecap] {
        guard let voci = v as? [Any] else { throw Rifiuto(frase: "points must be an array of objects with type, text and time.") }
        guard voci.count <= massimoPunti else { throw Rifiuto(frase: "points has \(voci.count) items: \(massimoPunti) at most.") }
        return try voci.enumerated().map { n, voce in
            let dove = "points[\(n)]: "
            guard let campi = voce as? [String: Any] else { throw Rifiuto(frase: dove + "must be an object with type, text and time.") }
            let tipo: PuntoRecap.Tipo
            switch campi["type"] as? String {
            case "decision": tipo = .decisione
            case "task": tipo = .compito
            case "question": tipo = .domanda
            case "point": tipo = .punto
            default: throw Rifiuto(frase: dove + "type must be point, decision, task or question.")
            }
            guard let testo = try frase(campi["text"], dove + "text", massimo: massimoTesto) else { throw Rifiuto(frase: dove + "text is empty.") }
            guard let secondi = (campi["time"] as? String).flatMap({ Self.secondi($0) }) else {
                throw Rifiuto(frase: dove + "time must be mm:ss or h:mm:ss, as in the timestamps of read_meeting.")
            }
            let chi = try frase(campi["who"], dove + "who", massimo: massimoNome)
            guard let riga = righe.last(where: { $0.tempo <= secondi }) ?? righe.first else {
                throw Rifiuto(frase: "The transcript of this meeting has no lines to tie a point to.")
            }
            return PuntoRecap(tipo: tipo, testo: testo, chi: tipo == .compito ? chi.map { comeNelTesto($0, righe) } : nil, riga: riga.id, secondi: riga.tempo)
        }
    }

    /// A name in the form the transcript uses, when it's there apart from case and accents.
    private static func comeNelTesto(_ nome: String, _ righe: [TestoRiunione.Riga]) -> String {
        let persone = TestoRiunione(righe: righe).persone
        if persone.contains(nome) { return nome }
        return persone.first { $0.compare(nome, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } ?? nome
    }

    /// An optional text field without spaces at the edges; nil when missing or empty.
    private static func frase(_ v: Any?, _ campo: String, massimo: Int) throws -> String? {
        guard let v, !(v is NSNull) else { return nil }
        guard let grezza = v as? String else { throw Rifiuto(frase: campo + " must be a string.") }
        let pulita = grezza.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pulita.count <= massimo else { throw Rifiuto(frase: campo + " is too long: \(massimo) characters at most.") }
        return pulita.isEmpty ? nil : pulita
    }

    /// Seconds from `mm:ss`, with minutes that can go past 59 as in `read_meeting`, or from `h:mm:ss`.
    private static func secondi(_ tempo: String) -> TimeInterval? {
        let pezzi = tempo.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard pezzi.count == 2 || pezzi.count == 3, (1...4).contains(pezzi[0].count), pezzi.dropFirst().allSatisfy({ $0.count == 2 }),
              pezzi.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let numeri = pezzi.compactMap { Int($0) }
        guard numeri.count == pezzi.count, numeri.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return TimeInterval(numeri.reduce(0) { $0 * 60 + $1 })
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

    /// Dates in the Mac's time zone, always written the same way.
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

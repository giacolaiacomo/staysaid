import Foundation
import Testing
@testable import VoceCore

@Suite struct ServerAssistentiTests {
    private let cartella: URL
    private let server: ServerAssistenti

    init() throws {
        let cartella = FileManager.default.temporaryDirectory.appendingPathComponent("assistenti-\(UUID().uuidString)")
        self.cartella = cartella
        func salva(_ r: Riunione) throws {
            let dir = cartella.appendingPathComponent(r.id.uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(r).write(to: dir.appendingPathComponent("riunione.json"))
        }
        var r = Riunione(id: UUID(uuidString: "1A2B3C4D-0000-4000-8000-000000000000")!, inizio: Date(timeIntervalSince1970: 1_780_000_000), app: "Zoom", durata: 1500, stato: .completa)
        let file = cartella.appendingPathComponent("testo.md")
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        try "# Cliente\n[00:05] **Tu:** Partiamo dal preventivo.\n[02:10] **Sara:** Il preventivo è pronto.\n".write(to: file, atomically: true, encoding: .utf8)
        r.testo = file.path; r.trascrizione = .fatta; r.nome = "Cliente"; r.persone = ["1": "Sara"]
        try salva(r)
        // A meeting that is recording: it is not shown and, above all, not touched.
        try salva(Riunione(inizio: Date(), app: "Meet"))
        server = ServerAssistenti(cartella: cartella, versione: "9.9")
    }

    private func chiama(_ nome: String, _ argomenti: [String: Any]) throws -> (testo: String, errore: Bool) {
        let richiesta = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": nome, "arguments": argomenti]])
        let risposta = try #require(server.rispondi(a: String(decoding: richiesta, as: UTF8.self)))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(risposta.utf8)) as? [String: Any])
        #expect(json["id"] as? Int == 7)
        let esito = try #require(json["result"] as? [String: Any])
        let testo = try #require((esito["content"] as? [[String: Any]])?.first?["text"] as? String)
        return (testo, esito["isError"] as? Bool ?? false)
    }

    @Test func siPresentaEdElencaQuattroStrumentiEUnoSoloScrive() throws {
        let i = try #require(server.rispondi(a: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#))
        #expect(i.contains(#""protocolVersion":"2025-03-26""#) && i.contains(#""name":"staysaid""#))
        #expect(i.contains("save_recap") && !i.contains("read-only"))
        #expect(server.rispondi(a: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let t = try #require(server.rispondi(a: #"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any])
        let strumenti = try #require((json["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        var solaLettura: [String: Bool] = [:]
        for s in strumenti {
            let nome = try #require(s["name"] as? String)
            solaLettura[nome] = (s["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool
        }
        #expect(strumenti.count == 4)
        #expect(solaLettura == ["list_meetings": true, "read_meeting": true, "search_meetings": true, "save_recap": false])
        #expect(try #require(server.rispondi(a: #"{"jsonrpc":"2.0","id":2,"method":"boh"}"#)).contains("-32601"))
        #expect(try #require(server.rispondi(a: "non json")).contains("-32700"))
    }

    @Test func elencaSoloLeTrascritte() throws {
        let e = try chiama("list_meetings", [:])
        #expect(e.testo.hasPrefix("1a2b3c4d · ") && e.testo.contains("Cliente · 25 min · Sara"))
        #expect(!e.testo.contains("Meet") && !e.errore)
        #expect(try chiama("list_meetings", ["query": "sara"]).testo.contains("Cliente"))
        #expect(try chiama("list_meetings", ["query": "nessuno"]).testo == "No meetings found.")
        #expect(try chiama("list_meetings", ["since": "2099-01-01"]).testo == "No meetings found.")
        #expect(try chiama("list_meetings", ["since": "ieri"]).errore)
    }

    @Test func leggeUnaRiunioneAncheAPezzi() throws {
        let tutto = try chiama("read_meeting", ["meeting": "1A2B3C4D"])
        #expect(tutto.testo.contains("[00:05] Tu: Partiamo dal preventivo.") && tutto.testo.contains("[02:10] Sara:"))
        let pezzo = try chiama("read_meeting", ["meeting": "1a2b3c4d", "from_minute": 2])
        #expect(!pezzo.testo.contains("Partiamo") && pezzo.testo.contains("Sara"))
        #expect(try chiama("read_meeting", ["meeting": "zzzz"]).errore)
    }

    @Test func cercaChiLHaDetto() throws {
        let c = try chiama("search_meetings", ["query": "PREVENTIVO"])
        #expect(c.testo.hasPrefix("2 lines found.") && c.testo.contains("## 1a2b3c4d") && c.testo.contains("[02:10] Sara"))
        #expect(try chiama("search_meetings", ["query": "e pronto"]).testo.hasPrefix("1 lines"))
        #expect(try chiama("search_meetings", ["query": "fattura"]).testo.hasPrefix("Nobody"))
        #expect(try chiama("search_meetings", ["query": "x"]).errore)
    }

    @Test func nonToccaLaRiunioneInCorso() throws {
        let prima = try FileManager.default.subpathsOfDirectory(atPath: cartella.path).sorted()
        let inCorso = RiunioniInLettura.tutte(in: cartella).filter { $0.stato == .inCorso }
        _ = try chiama("list_meetings", [:])
        #expect(inCorso.count == 1)
        #expect(RiunioniInLettura.tutte(in: cartella).filter { $0.stato == .inCorso }.count == 1)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: cartella.path).sorted() == prima)
    }

    // MARK: save_recap

    private var dir: URL { cartella.appendingPathComponent("1A2B3C4D-0000-4000-8000-000000000000") }
    private var trascrizione: URL { cartella.appendingPathComponent("testo.md") }

    private func punto(_ tipo: String = "decision", _ testo: String = "Si parte lunedì.", _ tempo: String = "00:05", who: String? = nil) -> [String: Any] {
        var p: [String: Any] = ["type": tipo, "text": testo, "time": tempo]
        if let who { p["who"] = who }
        return p
    }

    private func salvaRecap(_ punti: [[String: Any]], riassunto: String? = nil, riunione: String = "1a2b3c4d") throws -> (testo: String, errore: Bool) {
        var argomenti: [String: Any] = ["meeting": riunione, "points": punti, "assistant": "Claude"]
        if let riassunto { argomenti["summary"] = riassunto }
        return try chiama("save_recap", argomenti)
    }

    /// Every file under the meetings folder, with its bytes.
    private func contenuti() throws -> [String: Data] {
        var tutti: [String: Data] = [:]
        for nome in try FileManager.default.subpathsOfDirectory(atPath: cartella.path) {
            var eCartella: ObjCBool = false
            let url = cartella.appendingPathComponent(nome)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &eCartella), !eCartella.boolValue else { continue }
            tutti[nome] = try Data(contentsOf: url)
        }
        return tutti
    }

    @Test func salvaIlRecapNellaCartellaDellaRiunione() throws {
        let e = try salvaRecap([punto("decision", "  Si parte dal preventivo. ", "00:05"), punto("task", "Mandare il preventivo", "02:10", who: "Sara")], riassunto: "Si è parlato del preventivo.")
        #expect(!e.errore)
        #expect(e.testo.hasPrefix("Recap saved for 1a2b3c4d · ") && e.testo.hasSuffix(": 2 points, with a summary."))
        let recap = try #require(RecapRiunione.leggi(in: dir))
        #expect(recap.autore == .assistente(nome: "Claude"))
        #expect(recap.punti.map(\.tipo) == [.decisione, .compito])
        #expect(recap.punti.map(\.testo) == ["Si parte dal preventivo.", "Mandare il preventivo"])
        #expect(recap.punti.map(\.riga) == [0, 1])
        #expect(recap.punti.map(\.secondi) == [5, 130])
        #expect(recap.punti.map(\.chi) == [nil, "Sara"])
        #expect(recap.riassunto == "Si è parlato del preventivo.")
        let testo = TestoRiunione.leggi(try String(contentsOf: trascrizione, encoding: .utf8))
        #expect(recap.impronta == RecapRiunione.impronta(di: testo))
        let permessi = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(RecapRiunione.nomeFile).path)[.posixPermissions] as? NSNumber
        #expect(permessi?.intValue == 0o600)
    }

    @Test func ilPuntoSiAgganciaAllaRigaPrecedente() throws {
        #expect(try !salvaRecap([punto("decision", "In mezzo", "01:40"), punto("decision", "Prima di tutto", "00:01"), punto("decision", "Con le ore", "1:00:00")]).errore)
        let recap = try #require(RecapRiunione.leggi(in: dir))
        #expect(recap.punti.map(\.riga) == [0, 0, 1])
        #expect(recap.punti.map(\.secondi) == [5, 5, 130])
    }

    /// A mark between two spoken lines counts in the line ids, but no point is tied to it.
    @Test func unSegnoNonPrendePunti() throws {
        try "[00:05] **Tu:** Prima.\n[01:00] — Pausa —\n[02:10] **Sara:** Dopo.\n".write(to: trascrizione, atomically: true, encoding: .utf8)
        #expect(try !salvaRecap([punto("decision", "Dopo il segno", "01:30"), punto("decision", "Alla fine", "02:10")]).errore)
        #expect(try #require(RecapRiunione.leggi(in: dir)).punti.map(\.riga) == [0, 2])
    }

    @Test func chiFaIlCompitoPrendeLaFormaDellaTrascrizione() throws {
        try "[00:05] **Tu:** Partiamo.\n[02:10] **Marta:** Ci penso io.\n[03:00] **Niccolò:** Bene.\n".write(to: trascrizione, atomically: true, encoding: .utf8)
        let punti = [punto("task", "Uno", who: "marta"), punto("decision", "Due", who: "Marta"), punto("task", "Tre", who: "Qualcuno"),
                     punto("task", "Quattro", who: "niccolo"), punto("task", "Cinque", who: "  "), punto("task", "Sei")]
        #expect(try !salvaRecap(punti).errore)
        #expect(try #require(RecapRiunione.leggi(in: dir)).punti.map(\.chi) == ["Marta", nil, "Qualcuno", "Niccolò", nil, nil])
    }

    @Test func unRecapSbagliatoNonScriveNiente() throws {
        let prima = try contenuti()
        let inCorso = try #require(RiunioniInLettura.tutte(in: cartella).first { $0.stato == .inCorso })
        for codice in ["zzzz", "", "../1a2b3c4d", inCorso.codice] {
            let e = try salvaRecap([punto()], riunione: codice)
            #expect(e.errore && e.testo.hasPrefix("No meeting with that code."))
        }
        let tipo = try salvaRecap([punto(), punto("idea")])
        #expect(tipo.errore && tipo.testo.hasPrefix("points[1]: type"))
        for tempo in ["boh", "", "12", "00:75", "1:75:00", "-1:05", "99999999999999999999:00", "1:2:3:4"] {
            let e = try salvaRecap([punto("decision", "Testo", tempo)])
            #expect(e.errore && e.testo.hasPrefix("points[0]: time"), "\(tempo)")
        }
        #expect(try salvaRecap([punto("decision", "")]).errore)
        #expect(try salvaRecap([punto("decision", " \n ")]).errore)
        #expect(try salvaRecap([punto("decision", String(repeating: "a", count: 501))]).errore)
        #expect(try salvaRecap([punto("task", "Testo", who: String(repeating: "a", count: 81))]).errore)
        #expect(try salvaRecap(Array(repeating: punto(), count: 201)).errore)
        #expect(try salvaRecap([]).errore)
        #expect(try salvaRecap([], riassunto: "  ").errore)
        #expect(try salvaRecap([punto()], riassunto: String(repeating: "a", count: 2001)).errore)
        #expect(try chiama("save_recap", ["meeting": "1a2b3c4d", "summary": "Senza punti"]).errore)
        #expect(try contenuti() == prima)
    }

    @Test func senzaTrascrizioneSulDiscoNonSalva() throws {
        try FileManager.default.removeItem(at: trascrizione)
        let e = try salvaRecap([punto()])
        #expect(e.errore && e.testo == "The transcript file of this meeting is missing.")
        #expect(RecapRiunione.leggi(in: dir) == nil)
    }

    @Test func ilSoloRiassuntoBasta() throws {
        let e = try salvaRecap([], riassunto: "Riunione breve.")
        #expect(!e.errore && e.testo.hasSuffix(": 0 points, with a summary."))
        let recap = try #require(RecapRiunione.leggi(in: dir))
        #expect(recap.punti.isEmpty && recap.riassunto == "Riunione breve.")
    }

    @Test func unPuntoSoloSiDiceAlSingolare() throws {
        #expect(try salvaRecap([punto()]).testo.hasSuffix(": 1 point."))
        #expect(try salvaRecap([punto()], riassunto: "Riunione breve.").testo.hasSuffix(": 1 point, with a summary."))
    }

    @Test func ilSecondoRecapSostituisceIlPrimo() throws {
        #expect(try !salvaRecap([punto("decision", "Vecchio")], riassunto: "Vecchio riassunto").errore)
        let e = try salvaRecap([punto("question", "Nuovo")])
        #expect(!e.errore && e.testo.hasSuffix(": 1 point."))
        let recap = try #require(RecapRiunione.leggi(in: dir))
        #expect(recap.punti.map(\.testo) == ["Nuovo"] && recap.riassunto == nil)
    }

    @Test func salvareIlRecapNonToccaAltriFile() throws {
        let prima = try contenuti()
        #expect(try !salvaRecap([punto()], riassunto: "Riassunto").errore)
        var dopo = try contenuti()
        let recap = dopo.removeValue(forKey: "\(dir.lastPathComponent)/\(RecapRiunione.nomeFile)")
        #expect(recap != nil)
        #expect(dopo == prima)
    }

    @Test func leggendoLaRiunioneSiVedeIlRecap() throws {
        let vecchio = "(written before the transcript was last edited)"
        #expect(try !chiama("read_meeting", ["meeting": "1a2b3c4d"]).testo.contains("Recap"))
        #expect(try !salvaRecap([punto("decision", "Si parte lunedì.")]).errore)

        let tutto = try chiama("read_meeting", ["meeting": "1a2b3c4d"]).testo
        #expect(tutto.contains("\n\nRecap\n\nDecisions\n- [00:05] Si parte lunedì.\n\n[00:05] Tu: Partiamo dal preventivo.\n"))
        #expect(!tutto.contains(vecchio))
        #expect(try !chiama("read_meeting", ["meeting": "1a2b3c4d", "from_minute": 2]).testo.contains("Recap"))
        #expect(try !chiama("read_meeting", ["meeting": "1a2b3c4d", "to_minute": 2]).testo.contains("Recap"))

        try "[00:05] **Tu:** Partiamo dal contratto.\n".write(to: trascrizione, atomically: true, encoding: .utf8)
        #expect(try chiama("read_meeting", ["meeting": "1a2b3c4d"]).testo.contains("Recap\n\(vecchio)\n\nDecisions\n"))
    }
}

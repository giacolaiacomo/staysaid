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
        // Una riunione che sta registrando: non si mostra e, soprattutto, non si tocca.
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

    @Test func siPresentaEdElencaTreStrumentiInSolaLettura() throws {
        let i = try #require(server.rispondi(a: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#))
        #expect(i.contains(#""protocolVersion":"2025-03-26""#) && i.contains(#""name":"vocely""#))
        #expect(server.rispondi(a: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let t = try #require(server.rispondi(a: #"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#))
        for nome in ["list_meetings", "read_meeting", "search_meetings"] { #expect(t.contains(nome)) }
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
}

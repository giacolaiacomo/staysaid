import Foundation
import Testing
@testable import VoceCore

@Suite struct RicercaRiunioniTests {
    private let testo = TestoRiunione.leggi("""
    # Riunione
    [00:05] **Tu:** Partiamo dal preventivo per il cliente.
    [00:12] — Pausa —
    [01:10] **Sara:** Il PREVENTIVO è pronto, manca solo la firma.
    [02:00] **Tu:** Perfetto, però la città è lontana.
    """)

    @Test func trovaLeBattuteSenzaBadareAMaiuscoleEAccenti() throws {
        let t = try #require(RicercaRiunioni.cerca("preventivo", in: testo, brani: 1))
        #expect(t.totale == 2)
        #expect(t.brani.map(\.riga.tempo) == [5])
        #expect(RicercaRiunioni.cerca("citta", in: testo, brani: 3)?.brani.first?.riga.tempo == 120)
        #expect(RicercaRiunioni.cerca("pausa", in: testo, brani: 3) == nil)
        #expect(RicercaRiunioni.cerca("fattura", in: testo, brani: 3) == nil)
    }

    @Test func ilRitaglioTieneLaParolaETagliaSugliSpazi() {
        let lungo = String(repeating: "parola ", count: 30) + "preventivo " + String(repeating: "coda ", count: 40)
        let r = RicercaRiunioni.ritaglio(lungo, intorno: lungo.range(of: "preventivo")!)
        #expect(r.contains("preventivo"))
        #expect(r.hasPrefix("…parola") && r.hasSuffix("coda…"))
        #expect(r.count < 170)
        #expect(RicercaRiunioni.ritaglio("solo preventivo", intorno: "solo preventivo".range(of: "preventivo")!) == "solo preventivo")
    }

    @Test func cercaNeiFileERileggeQuelliCambiati() async throws {
        let cartella = FileManager.default.temporaryDirectory.appendingPathComponent("ricerca-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cartella) }
        let file = cartella.appendingPathComponent("a.md")
        try "[00:01] **Tu:** Parliamo del budget.".write(to: file, atomically: true, encoding: .utf8)
        var con = Riunione(inizio: Date(timeIntervalSince1970: 0), app: nil), senza = Riunione(inizio: Date(timeIntervalSince1970: 0), app: nil)
        con.testo = file.path
        senza.testo = cartella.appendingPathComponent("manca.md").path
        let ricerca = RicercaRiunioni()
        #expect(await ricerca.cerca("budget", in: [con, senza]).keys.map { $0 } == [con.id])
        #expect(await ricerca.cerca("b", in: [con]).isEmpty)
        try "[00:01] **Tu:** Parliamo del contratto.".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        #expect(await ricerca.cerca("budget", in: [con]).isEmpty)
        #expect(await ricerca.cerca("contratto", in: [con]).count == 1)
    }

    @Test func perAssistenteMetteLaRichiestaESoloLeBattute() {
        let t = testo.perAssistente(titolo: "Cliente", richiesta: "Riassumi.")
        #expect(t.hasPrefix("Riassumi.\n\n# Cliente\n\n[00:05] Tu: Partiamo"))
        #expect(t.contains("[01:10] Sara: Il PREVENTIVO"))
        #expect(!t.contains("Pausa") && !t.contains("**"))
    }
}

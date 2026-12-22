import Foundation
import Testing
@testable import VoceCore

@Suite struct TestoRiunioneTests {
    @Test func leggeBattuteSegniEPause() {
        let testo = TestoRiunione.leggi("""
        # Riunione su Zoom

        Inizio: 2026-12-17 16:00. Durata: 62 minuti. Parlanti: 2.
        Riunione: 1a2b3c4d

        [00:03] **Tu:** Buongiorno a tutti.
        [00:09] **Sara:** Ciao, partiamo: dal budget.
        [01:15] — Segno —
        [02:00] — Pausa fino a 03:10 —
        [61:05] **Persona 2:** Chiudiamo qui.
        """)
        #expect(testo.righe.count == 5)
        #expect(testo.righe[0] == .init(id: 0, tempo: 3, chi: "Tu", testo: "Buongiorno a tutti."))
        #expect(testo.righe[1].chi == "Sara")
        #expect(testo.righe[1].testo == "Ciao, partiamo: dal budget.")
        #expect(testo.righe[2] == .init(id: 2, tempo: 75, chi: nil, testo: "Segno"))
        #expect(testo.righe[3].testo == "Pausa fino a 03:10")
        #expect(testo.righe[4].tempo == 3665)
        #expect(testo.persone == ["Tu", "Sara", "Persona 2"])
    }

    @Test func unaRigaAggiuntaAManoContinuaLaBattuta() {
        let testo = TestoRiunione.leggi("[00:01] **Tu:** Prima riga.\nseconda riga scritta a mano\n[00:05] **Altri:** Ok.")
        #expect(testo.righe.count == 2)
        #expect(testo.righe[0].testo == "Prima riga.\nseconda riga scritta a mano")
    }

    @Test func correggeIlTestoETieneIlResto() throws {
        let prima = "# Riunione\n\nRiunione: 1a2b3c4d\n\n[00:03] **Tu:** Buongiorno a tuti.\n[00:09] **Sara:** Ciao.\n"
        let dopo = try #require(TestoRiunione.corretto(prima, riga: 0, testo: "Buongiorno a tutti."))
        #expect(dopo == "# Riunione\n\nRiunione: 1a2b3c4d\n\n[00:03] **Tu:** Buongiorno a tutti.\n[00:09] **Sara:** Ciao.\n")
    }

    @Test func cambiaChiParlaSoloInQuellaBattuta() throws {
        let prima = "[00:03] **Persona 1:** Uno.\n[00:09] **Persona 1:** Due.\n[00:12] — Segno —\n[00:15] **Tu:** Tre."
        let dopo = try #require(TestoRiunione.corretto(prima, riga: 1, chi: "Persona 2"))
        #expect(dopo == "[00:03] **Persona 1:** Uno.\n[00:09] **Persona 2:** Due.\n[00:12] — Segno —\n[00:15] **Tu:** Tre.")
        // Le righe si contano come in `leggi`: il segno e' la 2, l'ultima battuta la 3.
        #expect(TestoRiunione.corretto(prima, riga: 3, testo: "Quattro.")?.hasSuffix("[00:15] **Tu:** Quattro.") == true)
    }

    @Test func laBattutaCorrettaStaSuUnaRigaSola() throws {
        let prima = "[00:01] **Tu:** Prima riga.\nseconda riga a mano\n\n[00:05] **Altri:** Ok.\n"
        let dopo = try #require(TestoRiunione.corretto(prima, riga: 0, testo: "Prima riga,\nseconda riga."))
        #expect(dopo == "[00:01] **Tu:** Prima riga, seconda riga.\n\n[00:05] **Altri:** Ok.\n")
        // Un nome non puo' rompere l'etichetta.
        let nome = try #require(TestoRiunione.corretto(prima, riga: 1, chi: "Sara: **capo**"))
        #expect(TestoRiunione.leggi(nome).righe[1].chi == "Sara capo")
    }

    @Test func nienteDaCorreggere() {
        let prima = "[00:03] **Tu:** Uno.\n[00:12] — Segno —"
        #expect(TestoRiunione.corretto(prima, riga: 0, testo: "Uno.") == nil)
        #expect(TestoRiunione.corretto(prima, riga: 0, testo: "  ") == nil)
        #expect(TestoRiunione.corretto(prima, riga: 1, testo: "Altro") == nil)
        #expect(TestoRiunione.corretto(prima, riga: 7, testo: "Altro") == nil)
    }

    @Test func senzaBattuteNonCiSonoRighe() {
        #expect(TestoRiunione.leggi("# Riunione\n\nNessuna parola riconosciuta.").righe.isEmpty)
    }
}

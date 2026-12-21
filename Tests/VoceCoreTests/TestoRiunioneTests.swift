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

    @Test func senzaBattuteNonCiSonoRighe() {
        #expect(TestoRiunione.leggi("# Riunione\n\nNessuna parola riconosciuta.").righe.isEmpty)
    }
}

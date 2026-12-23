import Foundation
import Testing
@testable import VoceCore

@Suite struct TestoRecapTests {
    private func recap(_ punti: [PuntoRecap], riassunto: String? = nil) -> RecapRiunione {
        RecapRiunione(autore: .assistente(nome: "Claude"), punti: punti, riassunto: riassunto, impronta: "")
    }

    private var pieno: RecapRiunione {
        recap([
            PuntoRecap(tipo: .domanda, testo: "Il budget è di 5.000 euro?", riga: 8, secondi: 300, daControllare: true),
            PuntoRecap(tipo: .decisione, testo: "Si rilascia venerdì.", riga: 6, secondi: 200),
            PuntoRecap(tipo: .compito, testo: "Mandare il preventivo.", chi: "Tu", riga: 2, secondi: 65.9),
            PuntoRecap(tipo: .decisione, testo: "Si parte dal preventivo.", riga: 0, secondi: 5),
            PuntoRecap(tipo: .compito, testo: "Prenotare la sala.", riga: 7, secondi: 250),
        ], riassunto: "Riunione sul preventivo.")
    }

    @Test func scriveTutteLeSezioniInOrdine() {
        #expect(pieno.comeTesto(titoli: .inglese) == """
        Recap

        Riunione sul preventivo.

        Decisions
        - [00:05] Si parte dal preventivo.
        - [03:20] Si rilascia venerdì.

        To do
        - [01:05] Tu: Mandare il preventivo.
        - [04:10] Prenotare la sala.

        Open questions
        - [05:00] Il budget è di 5.000 euro? (to check)
        """)
    }

    @Test func soloITipiChiestiEConINomiDaMostrare() {
        #expect(recap(pieno.punti).comeTesto(titoli: .inglese, tipi: [.compito], nome: { $0 == "Tu" ? "You" : $0 }) == """
        Recap

        To do
        - [01:05] You: Mandare il preventivo.
        - [04:10] Prenotare la sala.
        """)
    }

    @Test func daUnOraInSuIlMinutoHaLeOre() {
        let testo = recap([3725, 65, 3599, 3600].map { PuntoRecap(tipo: .decisione, testo: "x", riga: 0, secondi: $0) }).comeTesto(titoli: .inglese)
        #expect(testo == "Recap\n\nDecisions\n- [01:05] x\n- [59:59] x\n- [1:00:00] x\n- [1:02:05] x")
    }

    @Test func unRecapVuotoESoloIlTitolo() {
        #expect(recap([]).comeTesto(titoli: .inglese) == "Recap")
        #expect(recap([], riassunto: " \n").comeTesto(titoli: .inglese) == "Recap")
    }
}

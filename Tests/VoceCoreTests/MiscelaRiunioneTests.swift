import Foundation
import Testing
@testable import VoceCore

@Suite struct MiscelaRiunioneTests {
    /// 60 s: the others speak from 10 to 30 (and leak into the microphone at one fifth), you from 40 to 50.
    private func scena(rientro: Float) -> (mic: [Float], sis: [Float]) {
        var mic = [Float](repeating: 0.001, count: 1200), sis = [Float](repeating: 0.0005, count: 1200)
        for i in 200..<600 { sis[i] = 0.2; mic[i] = 0.001 + 0.2 * rientro }
        for i in 800..<1000 { mic[i] = 0.05 }
        return (mic, sis)
    }

    @Test func ilRitornoDegliAltriNonApreIlMicrofono() {
        let s = scena(rientro: 0.2)
        let esito = MiscelaRiunione.calcola(microfono: s.mic, sistema: s.sis)
        #expect(!esito.microfonoAperto[250...550].contains(true))
        #expect(!esito.microfonoAperto[810...990].contains(false))
        #expect(esito.sistemaAttivo[300] && !esito.sistemaAttivo[900])
    }

    @Test func leDueVociSuonanoAllaPari() {
        let s = scena(rientro: 0.2)
        let esito = MiscelaRiunione.calcola(microfono: s.mic, sistema: s.sis)
        // You at 0.05 and the others at 0.2: after the gain they're at the same level.
        #expect(abs(esito.guadagnoMicrofono * 0.05 - esito.guadagnoSistema * 0.2) < 0.001)
    }

    @Test func seParliSopraGliAltriIlMicrofonoSiApre() {
        var s = scena(rientro: 0.2)
        for i in 400..<420 { s.mic[i] = 0.3 }
        let esito = MiscelaRiunione.calcola(microfono: s.mic, sistema: s.sis)
        #expect(!esito.microfonoAperto[402...418].contains(false))
        #expect(!esito.microfonoAperto[250...380].contains(true))
    }

    @Test func unaTracciaSolaNonRompe() {
        let esito = MiscelaRiunione.calcola(microfono: [], sistema: [0.001, 0.2, 0.2, 0.001])
        #expect(esito.microfonoAperto == [false, false, false, false])
        #expect(esito.guadagnoMicrofono == 1)
    }
}

@Suite struct TempiBattutaTests {
    @Test func unTempoPerOgniParolaDelTesto() {
        let parole = [Parola(inizio: 1, fine: 1.4, testo: "Ciao"), Parola(inizio: 1.5, fine: 1.6, testo: ","),
                      Parola(inizio: 1.7, fine: 2, testo: "come"), Parola(inizio: 2.1, fine: 2.5, testo: "va?")]
        let battute = ComponiRiunione.battute(tu: parole, altri: [], turni: nil)
        #expect(battute.count == 1)
        #expect(battute[0].testo == "Ciao, come va?")
        #expect(battute[0].tempi == [1, 1.7, 2.1])
        #expect(battute[0].tempi.count == battute[0].testo.split(separator: " ").count)
    }
}

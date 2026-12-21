import Testing
@testable import VoceCore

@Suite struct SospettoMutoTests {
    /// Giri da 0,2 s, come il coordinatore.
    private func giri(_ n: Int, microfono: Float, sistema: Float, da stato: inout SospettoMuto) -> Bool {
        var scattato = false
        for _ in 0..<n { scattato = stato.passo(microfono: microfono, sistema: sistema, durata: 0.2) }
        return scattato
    }

    @Test func voceMentreGliAltriTaccionoFaScattareDopoOttoSecondi() {
        var s = SospettoMuto()
        #expect(!giri(39, microfono: 0.5, sistema: 0, da: &s))
        #expect(giri(2, microfono: 0.5, sistema: 0, da: &s))
    }

    @Test func laVoceDegliAltriCheRientraDalleCasseNonConta() {
        var s = SospettoMuto()
        #expect(!giri(600, microfono: 0.6, sistema: 0.5, da: &s))
    }

    @Test func ilSilenzioInMutoNonConta() {
        var s = SospettoMuto()
        #expect(!giri(600, microfono: 0.1, sistema: 0, da: &s))
    }

    @Test func unaFraseBreveNonBasta() {
        var s = SospettoMuto()
        #expect(!giri(20, microfono: 0.5, sistema: 0, da: &s))
        #expect(!giri(300, microfono: 0.05, sistema: 0, da: &s))
    }
}

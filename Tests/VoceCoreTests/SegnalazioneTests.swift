import Foundation
import Testing
@testable import VoceCore

@Suite struct SegnalazioneTests {
    private func corpo(_ s: Segnalazione, _ nome: String = "body") -> String? {
        s.indirizzo.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?.first { $0.name == nome }?.value
    }

    @Test func laPaginaPortaParoleEDati() {
        let s = Segnalazione(tipo: .problema, parole: "  Non incolla in C++ & Word\nSuccede sempre ", dati: ["Vocely: 0.12.0"])
        #expect(corpo(s) == "Non incolla in C++ & Word\nSuccede sempre\n\n---\n- Vocely: 0.12.0")
        #expect(corpo(s) == s.testo)
        #expect(corpo(s, "title") == "Bug: Non incolla in C++ & Word")
        #expect(s.indirizzo?.absoluteString.contains("+") == false)
    }

    @Test func ilTitoloLungoSiAccorcia() {
        let s = Segnalazione(tipo: .idea, parole: String(repeating: "parola ", count: 40), dati: [])
        #expect(s.titolo.hasPrefix("Idea: parola"))
        #expect(s.titolo.hasSuffix("…"))
        #expect(s.titolo.count <= 76)
    }

    @Test func unTestoLunghissimoStaNellIndirizzoETieneIDati() {
        let s = Segnalazione(tipo: .problema, parole: String(repeating: "è così ", count: 3_000), dati: ["macOS: 15.0"])
        #expect((s.indirizzo?.absoluteString.utf8.count ?? .max) <= Segnalazione.lunghezzaMassima)
        #expect(corpo(s)?.hasSuffix("…\n\n---\n- macOS: 15.0") == true)
        #expect(s.testo.count > 20_000)
    }
}

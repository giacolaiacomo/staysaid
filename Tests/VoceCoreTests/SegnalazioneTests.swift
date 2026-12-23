import Foundation
import Testing
@testable import VoceCore

@Suite struct SegnalazioneTests {
    @Test func laRichiestaPortaSoloQuelloCheSiVede() throws {
        let s = Segnalazione(tipo: .problema, parole: "  Non incolla\nmai ", contatto: " a@b.it ", dati: ["Staysaid: 0.13.0"])
        let corpo = try #require(s.richiesta.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: corpo) as? [String: AnyHashable])
        #expect(json == ["tipo": "problema", "parole": "Non incolla\nmai", "contatto": "a@b.it", "dati": ["Staysaid: 0.13.0"]])
        #expect(s.richiesta.httpMethod == "POST")
        #expect(s.richiesta.url?.scheme == "https")
    }

    @Test func unTestoLunghissimoRestaSottoIlLimiteDelServizio() {
        let s = Segnalazione(tipo: .idea, parole: String(repeating: "è", count: 100_000), dati: [])
        #expect((s.richiesta.httpBody?.count ?? .max) < 40_000)
    }

    @Test func soloDuecentounoVuolDireConsegnata() {
        #expect(throws: Never.self) { try Segnalazione.esito(stato: 201) }
        #expect(throws: Segnalazione.Errore.troppe) { try Segnalazione.esito(stato: 429) }
        for stato in [0, 200, 400, 502] { #expect(throws: Segnalazione.Errore.nonConsegnata) { try Segnalazione.esito(stato: stato) } }
    }
}

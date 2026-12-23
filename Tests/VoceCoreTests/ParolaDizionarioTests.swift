import Foundation
import Testing
@testable import VoceCore

@Suite struct ParolaDizionarioTests {
    private func coppie(_ d: Dizionario) -> [String] { d.voci.map { "\($0.sentito)>\($0.scritto)" } }

    @Test func leVociConLaStessaFormaStannoInsiemeENessunaSiPerde() {
        let d = Dizionario(voci: [("Naya", "ACME"), ("edging", "hedging"), ("in aya", "ACME")].map { VoceDizionario(sentito: $0.0, scritto: $0.1) })
        let parole = [ParolaDizionario](d)
        #expect(parole.map(\.scritto) == ["ACME", "hedging"])
        #expect(parole[0].sentiti == ["Naya", "in aya"])
        #expect(coppie(parole.dizionario) == ["Naya>ACME", "in aya>ACME", "edging>hedging"])
    }

    @Test func aggiungereAUnaParolaCheCeNonNeCreaUnAltra() {
        var parole = [ParolaDizionario]()
        let e1 = parole.aggiungi(sentito: "vocili", scritto: "Staysaid")
        #expect(e1)
        let e2 = parole.aggiungi(sentito: " vocally ", scritto: "Staysaid ")
        #expect(e2)
        let e3 = parole.aggiungi(sentito: "VOCILI", scritto: "Staysaid")
        #expect(e3)
        #expect(coppie(parole.dizionario) == ["vocally>Staysaid", "VOCILI>Staysaid"])
        let e4 = parole.aggiungi(sentito: "  ", scritto: "x")
        #expect(!e4)
        let e5 = parole.aggiungi(sentito: "x", scritto: "")
        #expect(!e5)
        #expect(parole.count == 1)
    }

    @Test func unModoSpostatoNonLasciaParoleVuote() {
        var parole = [ParolaDizionario]()
        parole.aggiungi(sentito: "coere", scritto: "Coere")
        parole.aggiungi(sentito: "coere", scritto: "Cohere")
        #expect(coppie(parole.dizionario) == ["coere>Cohere"])
    }

    @Test func inOrdineAlfabeticoECercandoAncheNegliErrori() {
        let parole = [ParolaDizionario(scritto: "Zoom", sentiti: ["zum"]), ParolaDizionario(scritto: "hedging", sentiti: ["edging"]),
                      ParolaDizionario(scritto: "Élite", sentiti: ["elit"]), ParolaDizionario(scritto: "ACME", sentiti: ["acne"])]
        #expect(parole.inOrdine().map(\.scritto) == ["ACME", "Élite", "hedging", "Zoom"])
        #expect(parole.inOrdine(cercando: "ZUM").map(\.scritto) == ["Zoom"])
        #expect(parole.inOrdine(cercando: "elite").map(\.scritto) == ["Élite"])
        #expect(parole.inOrdine(cercando: "xyz").isEmpty)
    }
}

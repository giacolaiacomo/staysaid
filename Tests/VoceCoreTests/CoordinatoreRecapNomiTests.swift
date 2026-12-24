import Foundation
import Testing
import VoceCore

/// A model with one answer, that tells the test the first time it has been asked.
private actor SessioneConUnaRisposta: SessioneRecap {
    private let risposta: String
    private let chiesto: @Sendable () async -> Void
    private var avvisato = false

    init(risposta: String, chiesto: @escaping @Sendable () async -> Void) {
        self.risposta = risposta; self.chiesto = chiesto
    }

    func rispondi(_ domanda: DomandaRecap) async throws -> String {
        if !avvisato {
            avvisato = true
            await chiesto()
        }
        return risposta
    }

    func chiudi() async {}
}

/// The transcript as the app would hand it over, changing under the coordinator's feet.
private actor TestoCheCambia {
    private var markdown: String
    init(_ markdown: String) { self.markdown = markdown }
    func leggi() -> TestoRiunione { TestoRiunione.leggi(markdown) }
    func sostituisci(_ vecchio: String, con nuovo: String) { markdown = markdown.replacingOccurrences(of: vecchio, with: nuovo) }
}

@Suite struct CoordinatoreRecapNomiTests {
    private static let riunione = """
    [00:01] **Persona 1:** Il volantino della festa lo stampiamo in trecento copie.

    [00:09] **Persona 2:** Va bene, la tipografia la chiamo io entro venerdì.

    [00:15] **Persona 2:** Poi vi mando il preventivo.

    """

    private func cartella() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor private func recap(dopoLaRisposta cambia: @escaping @Sendable (TestoCheCambia) async -> Void) async throws -> RecapRiunione {
        let testo = TestoCheCambia(Self.riunione)
        let righe = await testo.leggi().righe
        let dove = try cartella()
        let risposta = """
        {"punti":[{"tipo":"compito","testo":"Persona 2 chiama la tipografia entro venerdì.","chi":"Persona 2","riga":\(righe[1].id)}]}
        """
        let coordinatore = CoordinatoreRecap(agganci: .init(
            cartella: { _ in dove }, testo: { _ in await testo.leggi() }, libero: { true }, prepara: {},
            apri: { (SessioneConUnaRisposta(risposta: risposta) { await cambia(testo) }, .mac(modello: "Finto")) },
            conRiassunto: { false }), attesa: .milliseconds(5))
        coordinatore.chiedi(UUID())
        await coordinatore.attendi()
        return try #require(RecapRiunione.leggi(in: dove))
    }

    @Test @MainActor func ilNomeDatoMentreIlModelloScriveArrivaNelRecap() async throws {
        let recap = try await recap { await $0.sostituisci("Persona 2", con: "Marta") }
        #expect(recap.punti.count == 1)
        #expect(recap.punti.first?.chi == "Marta")
        #expect(recap.punti.first?.testo == "Marta chiama la tipografia entro venerdì.")
    }

    @Test @MainActor func duePersoneCheSiScambianoIlNomeRestanoDue() async throws {
        let recap = try await recap {
            await $0.sostituisci("Persona 1", con: "Scambio")
            await $0.sostituisci("Persona 2", con: "Persona 1")
            await $0.sostituisci("Scambio", con: "Persona 2")
        }
        #expect(recap.punti.first?.chi == "Persona 1")
    }

    @Test @MainActor func unaSolaBattutaCorrettaNonSpostaIPuntiDellaPersona() async throws {
        let recap = try await recap { await $0.sostituisci("**Persona 2:** Poi", con: "**Marta:** Poi") }
        #expect(recap.punti.first?.chi == "Persona 2")
        #expect(recap.punti.first?.testo == "Persona 2 chiama la tipografia entro venerdì.")
    }

    @Test @MainActor func seLeParoleCambianoLeEtichetteRestanoQuelleLette() async throws {
        let recap = try await recap {
            await $0.sostituisci("Persona 2", con: "Marta")
            await $0.sostituisci("trecento", con: "duecento")
        }
        #expect(recap.punti.first?.chi == "Persona 2")
    }
}

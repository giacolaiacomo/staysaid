import Foundation
import Testing
import VoceCore

/// A model that gives its answers in order. An answer of nil never comes: the request waits until it is cancelled.
private actor SessioneInFila: SessioneRecap {
    private var risposte: [String?]
    private let chiesto: @Sendable () async -> Void
    private(set) var domande: [DomandaRecap] = []
    private(set) var chiusa = false

    init(_ risposte: [String?], chiesto: @escaping @Sendable () async -> Void = {}) {
        self.risposte = risposte; self.chiesto = chiesto
    }

    func rispondi(_ domanda: DomandaRecap) async throws -> String {
        domande.append(domanda)
        await chiesto()
        guard let risposta = risposte.isEmpty ? nil : risposte.removeFirst() else {
            try await Task.sleep(for: .seconds(30))
            return ""
        }
        return risposta
    }

    func chiudi() async { chiusa = true }
}

/// The sessions the coordinator opens, one after the other.
private actor Aperture {
    private var sessioni: [SessioneInFila]
    init(_ sessioni: [SessioneInFila]) { self.sessioni = sessioni }
    func prossima() throws -> SessioneInFila {
        guard !sessioni.isEmpty else { throw ErroreRecap.nonParte }
        return sessioni.removeFirst()
    }
}

@MainActor private final class Interruttore {
    var libero = true
}

@Suite struct CoordinatoreRecapGuardieTests {
    private static let riunione = """
    [00:01] **Persona 1:** Il volantino della festa lo stampiamo in trecento copie.

    [00:09] **Persona 2:** Va bene, la tipografia la chiamo io entro venerdì.

    """

    /// The answer to a request that finds nothing.
    private static let niente = #"{"punti":[]}"#

    private func cartella() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var buona: String {
        let riga = TestoRiunione.leggi(Self.riunione).righe[1].id
        return """
        {"punti":[{"tipo":"compito","testo":"Persona 2 chiama la tipografia entro venerdì.","chi":"Persona 2","riga":\(riga)}]}
        """
    }

    @MainActor private func coordinatore(
        in dove: URL, aperture: Aperture, libero: @escaping @MainActor @Sendable () -> Bool = { true }
    ) -> CoordinatoreRecap {
        let testo = TestoRiunione.leggi(Self.riunione)
        return CoordinatoreRecap(agganci: .init(
            cartella: { _ in dove }, testo: { _ in testo }, libero: libero, prepara: {},
            apri: { (try await aperture.prossima(), .mac(modello: "Finto")) },
            conRiassunto: { false }), attesa: .milliseconds(5))
    }

    @Test @MainActor func unaRispostaCheNonSiLeggeNonCancellaIlRecapCheCera() async throws {
        let dove = try cartella()
        let testo = TestoRiunione.leggi(Self.riunione)
        let vecchio = RecapRiunione(
            autore: .assistente(nome: "Claude"),
            punti: ComponiRecap.punti(dalla: buona, pezzo: testo.righe, lingua: .italiano),
            riassunto: "Si stampa.", impronta: RecapRiunione.impronta(di: testo))
        try vecchio.scrivi(in: dove)
        let sessione = SessioneInFila(["{\"punti\":[{\"tipo\":\"compito\",\"testo\":\"e poi e poi e poi", ""])
        let coordinatore = coordinatore(in: dove, aperture: Aperture([sessione]))
        let id = UUID()
        coordinatore.chiedi(id)
        await coordinatore.attendi()

        #expect(coordinatore.stato(id) == .errore(.illeggibile))
        #expect(RecapRiunione.leggi(in: dove)?.punti.count == 1)
        #expect(RecapRiunione.leggi(in: dove)?.riassunto == "Si stampa.")
        // The second try is the same request with a little temperature.
        let domande = await sessione.domande
        #expect(domande.map(\.temperatura) == [0, 0.4])
        #expect(await sessione.chiusa)
    }

    @Test @MainActor func ilSecondoTentativoPuoRiuscire() async throws {
        let dove = try cartella()
        let coordinatore = coordinatore(in: dove, aperture: Aperture([SessioneInFila(["non lo so", buona, Self.niente])]))
        let id = UUID()
        coordinatore.chiedi(id)
        await coordinatore.attendi()

        #expect(coordinatore.stato(id) == .fermo)
        #expect(RecapRiunione.leggi(in: dove)?.punti.count == 1)
    }

    @Test @MainActor func unElencoVuotoEUnRecapValido() async throws {
        let dove = try cartella()
        let coordinatore = coordinatore(in: dove, aperture: Aperture([SessioneInFila([Self.niente, Self.niente])]))
        let id = UUID()
        coordinatore.chiedi(id)
        await coordinatore.attendi()

        #expect(coordinatore.stato(id) == .fermo)
        #expect(RecapRiunione.leggi(in: dove)?.punti.isEmpty == true)
    }

    @Test @MainActor func unaRegistrazioneCheCominciaFermaIlModelloCheStaScrivendo() async throws {
        let dove = try cartella()
        let interruttore = Interruttore()
        // The first model never answers: the recording starts as soon as it has been asked.
        let prima = SessioneInFila([nil]) { await MainActor.run { interruttore.libero = false } }
        let seconda = SessioneInFila([buona, Self.niente])
        let coordinatore = coordinatore(in: dove, aperture: Aperture([prima, seconda])) { interruttore.libero }
        let id = UUID()
        coordinatore.chiedi(id)

        for _ in 0..<400 where !(await prima.chiusa) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await prima.chiusa)
        #expect(coordinatore.stato(id) == .inCoda)
        #expect(RecapRiunione.leggi(in: dove) == nil)

        // The recording is over: the meeting starts again from the queue.
        interruttore.libero = true
        await coordinatore.attendi()
        #expect(coordinatore.stato(id) == .fermo)
        #expect(RecapRiunione.leggi(in: dove)?.punti.count == 1)
    }
}

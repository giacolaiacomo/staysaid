import Foundation
import Testing
import VoceCore

/// A model that answers from a list, and can fail at one question or hang on the first one until the test lets it go.
private actor SessioneFinta: SessioneRecap {
    private let scena: Scena
    private var risposte: [String]
    private let erroreAlla: Int?
    private let errore: ErroreRecap
    private let sospesa: Bool
    private let dopo: @Sendable (Int) async -> Void
    private let cancello = AsyncStream<Void>.makeStream()
    private(set) var domande: [DomandaRecap] = []
    private(set) var chiusure = 0

    init(scena: Scena, risposte: [String], erroreAlla: Int?, errore: ErroreRecap, sospesa: Bool,
         dopo: @escaping @Sendable (Int) async -> Void) {
        self.scena = scena
        self.risposte = risposte
        self.erroreAlla = erroreAlla
        self.errore = errore
        self.sospesa = sospesa
        self.dopo = dopo
    }

    func rispondi(_ domanda: DomandaRecap) async throws -> String {
        domande.append(domanda)
        let numero = domande.count
        if sospesa, numero == 1 {
            // The first request ends when the test unlocks it or when the task is cancelled.
            for await _ in cancello.stream { break }
            try Task.checkCancellation()
        }
        if numero == erroreAlla { throw errore }
        let risposta = risposte.isEmpty ? "" : risposte.removeFirst()
        await dopo(numero)
        return risposta
    }

    func sblocca() { cancello.continuation.yield() }

    func chiudi() async {
        chiusure += 1
        await scena.chiusa()
    }
}

/// The rest of the app as the coordinator sees it.
@MainActor
private final class Scena {
    var libero = true
    var conRiassunto = false
    private(set) var cartelle: [UUID: URL] = [:]
    private(set) var testi: [UUID: TestoRiunione] = [:]
    private(set) var eventi: [String] = []
    /// How many times the coordinator asked whether it may start.
    private(set) var controlli = 0
    private(set) var massimoAperte = 0
    private var aperte = 0
    private var aperture: [Result<SessioneFinta, ErroreRecap>] = []

    /// A meeting in a folder of its own. Without Markdown it has no transcript.
    func riunione(_ markdown: String?) throws -> UUID {
        let id = UUID()
        let dove = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: dove, withIntermediateDirectories: true)
        cartelle[id] = dove
        testi[id] = markdown.map(TestoRiunione.leggi)
        return id
    }

    /// The next session `apri` hands out.
    func sessione(_ risposte: [String], erroreAlla: Int? = nil, errore: ErroreRecap = .nonParte, sospesa: Bool = false,
                  dopo: @escaping @Sendable (Int) async -> Void = { _ in }) -> SessioneFinta {
        let nuova = SessioneFinta(scena: self, risposte: risposte, erroreAlla: erroreAlla, errore: errore, sospesa: sospesa, dopo: dopo)
        aperture.append(.success(nuova))
        return nuova
    }

    func aperturaFallita(_ errore: ErroreRecap) { aperture.append(.failure(errore)) }

    func coordinatore() -> CoordinatoreRecap {
        CoordinatoreRecap(
            agganci: CoordinatoreRecap.Agganci(
                cartella: { id in await self.cartelle[id] },
                testo: { id in await self.testi[id] },
                libero: { self.controllaLibero() },
                prepara: { await self.preparata() },
                apri: { try await self.apri() },
                conRiassunto: { self.conRiassunto }),
            attesa: .milliseconds(5))
    }

    func quante(_ evento: String) -> Int { eventi.filter { $0 == evento }.count }

    func file(_ id: UUID) -> RecapRiunione? { cartelle[id].flatMap { RecapRiunione.leggi(in: $0) } }

    func pulisci() {
        for cartella in cartelle.values { try? FileManager.default.removeItem(at: cartella) }
    }

    func chiusa() {
        eventi.append("chiudi")
        aperte -= 1
    }

    private func controllaLibero() -> Bool {
        controlli += 1
        return libero
    }

    private func preparata() { eventi.append("prepara") }

    private func apri() throws -> (sessione: any SessioneRecap, autore: RecapRiunione.Autore) {
        eventi.append("apri")
        guard !aperture.isEmpty else { throw ErroreRecap.motoreAssente }
        let sessione = try aperture.removeFirst().get()
        aperte += 1
        massimoAperte = max(massimoAperte, aperte)
        return (sessione, .mac(modello: "Finto"))
    }
}

private struct TempoFinito: Error {}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CoordinatoreRecapTests {
    private let frase = "Il volantino si stampa in trecento copie."
    private let breve = "[00:01] **Marta:** Il volantino si stampa in trecento copie.\n\n[00:09] **Luca:** Va bene, ci penso domani."

    /// More than 7,000 characters of talk, enough for several chunks.
    private var lungo: String {
        (0..<240).map { n in
            let tempo = String(format: "%02d:%02d", n * 5 / 60, n * 5 % 60)
            return "[\(tempo)] **\(n % 2 == 0 ? "Marta" : "Luca"):** Il volantino si stampa in trecento copie e poi lo portiamo nei negozi del centro."
        }.joined(separator: "\n\n")
    }

    private func risposta(riga: Int = 0) -> String {
        #"{"punti":[{"tipo":"decisione","testo":"\#(frase)","chi":"nessuno","riga":\#(riga)}]}"#
    }

    /// The answer to the second request of a chunk: no key points.
    private let niente = #"{"punti":[]}"#

    /// Two answers per chunk of a meeting: a point from the middle of the chunk, then no key points.
    private func risposte(per testo: TestoRiunione) -> [String] {
        ComponiRecap.pezzi(testo.righe).flatMap { [risposta(riga: $0[$0.count / 2].id), niente] }
    }

    private func recapScritto() -> RecapRiunione {
        RecapRiunione(
            creato: Date(timeIntervalSinceReferenceDate: 1000), autore: .assistente(nome: "Prova"),
            punti: [
                PuntoRecap(tipo: .decisione, testo: "Primo", riga: 0, secondi: 1),
                PuntoRecap(tipo: .domanda, testo: "Secondo", riga: 1, secondi: 9),
            ],
            impronta: "prima")
    }

    /// Waits for something in between: gives up after ten seconds.
    private func aspetta(_ condizione: () async -> Bool) async throws {
        let scadenza = ContinuousClock.now + .seconds(10)
        while !(await condizione()) {
            guard ContinuousClock.now < scadenza else { throw TempoFinito() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: the queue

    @Test func scriveIlRecapEChiudeIlModello() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let id = try scena.riunione(breve)
        let sessione = scena.sessione([risposta(), niente])
        let coordinatore = scena.coordinatore()
        let giro = coordinatore.giro

        coordinatore.chiedi(id)
        await coordinatore.attendi()

        let recap = try #require(scena.file(id))
        let testo = try #require(scena.testi[id])
        #expect(recap.punti.map(\.testo) == [frase])
        #expect(recap.punti.map(\.riga) == [0])
        #expect(recap.autore == .mac(modello: "Finto"))
        #expect(recap.impronta == RecapRiunione.impronta(di: testo))
        #expect(scena.eventi == ["prepara", "apri", "chiudi"])
        #expect(await sessione.chiusure == 1)
        #expect(coordinatore.stato(id) == .fermo)
        #expect(coordinatore.giro > giro)
    }

    @Test func dueRiunioniUnaAllaVolta() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let prima = try scena.riunione(breve)
        let seconda = try scena.riunione(breve.replacingOccurrences(of: "Marta", with: "Sara"))
        let sessioni = [scena.sessione([risposta(), niente]), scena.sessione([risposta(), niente])]
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(prima)
        coordinatore.chiedi(seconda)
        await coordinatore.attendi()

        #expect(scena.file(prima) != nil)
        #expect(scena.file(seconda) != nil)
        #expect(scena.massimoAperte == 1)
        #expect(scena.eventi == ["prepara", "apri", "chiudi", "prepara", "apri", "chiudi"])
        // In the order they were asked for.
        let alPrimo = await sessioni[0].domande.map(\.richiesta)
        let alSecondo = await sessioni[1].domande.map(\.richiesta)
        #expect(alPrimo.count == 2)
        #expect(alPrimo.first?.contains("[0] Marta: Il volantino") == true)
        #expect(alSecondo.count == 2)
        #expect(alSecondo.first?.contains("[0] Sara: Il volantino") == true)
    }

    @Test func chiestaDueVolteSiLavoraUnaVolta() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let id = try scena.riunione(breve)
        _ = scena.sessione([risposta(), niente])
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(id)
        coordinatore.chiedi(id)
        await coordinatore.attendi()

        #expect(scena.quante("apri") == 1)
    }

    // MARK: waiting for the Mac to be free

    @Test func aspettaCheIlMacSiaLibero() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        scena.libero = false
        let id = try scena.riunione(breve)
        _ = scena.sessione([risposta(), niente])
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(id)
        try await aspetta { scena.controlli >= 3 }
        #expect(coordinatore.stato(id) == .inCoda)
        #expect(scena.eventi.isEmpty)

        scena.libero = true
        await coordinatore.attendi()
        #expect(scena.file(id) != nil)
        #expect(coordinatore.stato(id) == .fermo)
    }

    @Test func seIlMacSiOccupaChiudeERiparteDaCapo() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let id = try scena.riunione(lungo)
        let testo = try #require(scena.testi[id])
        let risposte = self.risposte(per: testo)
        try #require(risposte.count >= 3)
        let prima = scena.sessione(risposte, dopo: { _ in await MainActor.run { scena.libero = false } })
        let seconda = scena.sessione(risposte)
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(id)
        try await aspetta {
            guard await prima.chiusure == 1 else { return false }
            return coordinatore.stato(id) == .inCoda
        }
        #expect(await prima.domande.count == 1)
        #expect(scena.file(id) == nil)

        scena.libero = true
        await coordinatore.attendi()
        #expect(scena.file(id)?.punti.count == risposte.count / 2)
        #expect(await seconda.domande.count == risposte.count)
        #expect(await prima.chiusure == 1)
        #expect(await seconda.chiusure == 1)
        #expect(scena.quante("apri") == 2)
        #expect(scena.massimoAperte == 1)
    }

    // MARK: errors

    @Test func modelloAssenteNonFermaLaCoda() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let prima = try scena.riunione(breve)
        let seconda = try scena.riunione(breve)
        scena.aperturaFallita(.modelloAssente)
        _ = scena.sessione([risposta(), niente])
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(prima)
        coordinatore.chiedi(seconda)
        await coordinatore.attendi()

        #expect(coordinatore.stato(prima) == .errore(.modelloAssente))
        #expect(scena.file(prima) == nil)
        #expect(coordinatore.stato(seconda) == .fermo)
        #expect(scena.file(seconda) != nil)
    }

    @Test func unErroreAMetaLasciaIlRecapDiPrima() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let id = try scena.riunione(lungo)
        let vecchio = recapScritto()
        try vecchio.scrivi(in: #require(scena.cartelle[id]))
        let testo = try #require(scena.testi[id])
        let sessione = scena.sessione(risposte(per: testo), erroreAlla: 2, errore: .rifiutata(500))
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(id)
        await coordinatore.attendi()

        #expect(coordinatore.stato(id) == .errore(.rifiutata(500)))
        #expect(await sessione.domande.count == 2)
        #expect(await sessione.chiusure == 1)
        #expect(scena.file(id) == vecchio)
    }

    @Test func senzaTestoNonApreIlModello() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let muta = try scena.riunione(nil)
        let soloSegni = try scena.riunione("[00:05] — Segno —")
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(muta)
        coordinatore.chiedi(soloSegni)
        await coordinatore.attendi()

        #expect(coordinatore.stato(muta) == .errore(.senzaTesto))
        #expect(coordinatore.stato(soloSegni) == .errore(.senzaTesto))
        #expect(scena.quante("apri") == 0)
    }

    // MARK: stopping

    @Test func annullaQuellaInCorso() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let id = try scena.riunione(breve)
        let sessione = scena.sessione([risposta(), niente], sospesa: true)
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(id)
        try await aspetta { await sessione.domande.count == 1 }
        coordinatore.annulla(id)
        await coordinatore.attendi()

        #expect(await sessione.chiusure == 1)
        #expect(scena.file(id) == nil)
        #expect(coordinatore.stato(id) == .fermo)
    }

    @Test func annullaQuellaInCoda() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let prima = try scena.riunione(breve)
        let seconda = try scena.riunione(breve)
        let sessione = scena.sessione([risposta(), niente], sospesa: true)
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(prima)
        coordinatore.chiedi(seconda)
        try await aspetta { await sessione.domande.count == 1 }
        coordinatore.annulla(seconda)
        await sessione.sblocca()
        await coordinatore.attendi()

        #expect(scena.file(prima) != nil)
        #expect(scena.file(seconda) == nil)
        #expect(coordinatore.stato(seconda) == .fermo)
        #expect(scena.quante("apri") == 1)
    }

    @Test func chiudiFermaTutto() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let prima = try scena.riunione(breve)
        let seconda = try scena.riunione(breve)
        let sessione = scena.sessione([risposta(), niente], sospesa: true)
        let coordinatore = scena.coordinatore()

        coordinatore.chiedi(prima)
        coordinatore.chiedi(seconda)
        try await aspetta { await sessione.domande.count == 1 }
        await coordinatore.chiudi()

        #expect(await sessione.chiusure == 1)
        #expect(coordinatore.stati.isEmpty)
        await coordinatore.attendi()
        #expect(scena.file(prima) == nil)
        #expect(scena.file(seconda) == nil)
        #expect(scena.quante("apri") == 1)
    }

    // MARK: the sentences on top

    /// Writes the recap of a short meeting whose model gives these answers after the points.
    private func conRiassunto(_ scelta: Bool, _ dopoIPunti: [String]) async throws -> (recap: RecapRiunione, domande: [DomandaRecap]) {
        let scena = Scena()
        defer { scena.pulisci() }
        scena.conRiassunto = scelta
        let id = try scena.riunione(breve)
        let sessione = scena.sessione([risposta(), niente] + dopoIPunti)
        let coordinatore = scena.coordinatore()
        coordinatore.chiedi(id)
        await coordinatore.attendi()
        return (try #require(scena.file(id)), await sessione.domande)
    }

    @Test func riassuntoSenzaSpaziAiBordi() async throws {
        let (recap, domande) = try await conRiassunto(true, ["\n  Si stampa il volantino. \n"])
        let lingua = ComponiRecap.lingua(di: TestoRiunione.leggi(breve).righe)
        #expect(recap.riassunto == "Si stampa il volantino.")
        #expect(domande.count == 3)
        #expect(domande.first?.schema != nil)
        #expect(domande.last?.schema == nil)
        #expect(domande.last == ComponiRecap.domandaRiassunto(recap.punti, lingua: lingua))
    }

    @Test func riassuntoVuotoSiChiedeUnaSecondaVolta() async throws {
        let (recap, domande) = try await conRiassunto(true, ["", "Si stampa il volantino.", "Terza."])
        #expect(recap.riassunto == "Si stampa il volantino.")
        #expect(domande.filter { $0.schema == nil }.count == 2)
    }

    @Test func dueRiassuntiVuotiENienteTerzaDomanda() async throws {
        let (recap, domande) = try await conRiassunto(true, ["", " \n", "Terza."])
        #expect(recap.riassunto == nil)
        #expect(domande.filter { $0.schema == nil }.count == 2)
    }

    @Test func senzaLaSceltaNienteRiassunto() async throws {
        let (recap, domande) = try await conRiassunto(false, ["Non richiesto."])
        #expect(recap.riassunto == nil)
        #expect(domande.count == 2)
        #expect(domande.allSatisfy { $0.schema != nil })
    }

    // MARK: the file

    @Test func leggeToglieUnPuntoECancella() async throws {
        let scena = Scena()
        defer { scena.pulisci() }
        let id = try scena.riunione(breve)
        let recap = recapScritto()
        try recap.scrivi(in: #require(scena.cartelle[id]))
        let coordinatore = scena.coordinatore()
        #expect(await coordinatore.leggi(id) == recap)

        var giro = coordinatore.giro
        await coordinatore.togli(punto: recap.punti[0].id, da: id)
        #expect(scena.file(id)?.punti == [recap.punti[1]])
        #expect(coordinatore.giro > giro)

        giro = coordinatore.giro
        await coordinatore.cancella(id)
        #expect(await coordinatore.leggi(id) == nil)
        #expect(coordinatore.giro > giro)
    }
}

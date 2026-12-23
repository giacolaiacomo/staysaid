import Foundation
import Testing
@testable import VoceCore

// MARK: fakes

private actor Sbarra {
    private var aperta = false
    private var attese: [CheckedContinuation<Void, Never>] = []
    func aspetta() async {
        if aperta { return }
        await withCheckedContinuation { attese.append($0) }
    }
    func apri() {
        aperta = true
        attese.forEach { $0.resume() }
        attese = []
    }
}

private struct TracciaNonDisponibile: Error {}

private actor FintaTraccia: RegistratoreTraccia {
    private let durata: TimeInterval
    private var fallisce: Bool
    private let sbarra: Sbarra?
    private var attiva = false
    private var avvisatori: [@Sendable (EventoTraccia) -> Void] = []
    private(set) var tentativi = 0
    private(set) var origini: [OrigineTempo] = []
    private(set) var file: [URL] = []
    private(set) var fermate: [UInt64] = []

    init(durata: TimeInterval, fallisce: Bool = false, sbarra: Sbarra? = nil) {
        self.durata = durata; self.fallisce = fallisce; self.sbarra = sbarra
    }

    func avvia(su file: URL, origine: OrigineTempo, suEvento: @escaping @Sendable (EventoTraccia) -> Void) async throws {
        tentativi += 1
        avvisatori.append(suEvento)
        if let sbarra { await sbarra.aspetta() }
        if fallisce { throw TracciaNonDisponibile() }
        attiva = true
        origini.append(origine)
        self.file.append(file)
    }

    func ferma(a host: UInt64) async -> TimeInterval {
        fermate.append(host)
        defer { attiva = false }
        return attiva ? durata : 0
    }

    func guarisci() { fallisce = false }

    /// Sends an event with the notifier received at start number `avvio` (from 0).
    func emetti(_ evento: EventoTraccia, avvio: Int) { avvisatori[avvio](evento) }
}

private actor FintoMuto: LettoreMuto {
    private var valore: Bool?
    /// The apps whose mute was read.
    private(set) var app: Set<String> = []
    init(_ valore: Bool?) { self.valore = valore }
    func imposta(_ v: Bool?) { valore = v }
    func inMuto(app: String) async -> Bool? {
        self.app.insert(app)
        return valore
    }
}

@MainActor private final class Avvisi {
    var voci: [(testo: String, errore: Bool)] = []
    var testi: [String] { voci.map(\.testo) }
    var errori: [Bool] { voci.map(\.errore) }
}

// MARK: helpers

private let zoom = Chiamata(id: "us.zoom.xos", nome: "Zoom")
private let meet = Chiamata(id: "com.google.Chrome", nome: "Google Chrome")

@MainActor
private struct Banco {
    let cartella: URL
    let archivio: ArchivioRiunioni
    let microfono: FintaTraccia
    let sistema: FintaTraccia
    let avvisi = Avvisi()
    let coordinatore: CoordinatoreRiunioni

    init(durataMicrofono: TimeInterval = 5, durataSistema: TimeInterval = 7,
         microfonoFallisce: Bool = false, sistemaFallisce: Bool = false, sbarra: Sbarra? = nil,
         attesaRecupero: Duration = .seconds(60), muto: FintoMuto? = nil,
         interruttore: InterruttoreMuto = InterruttoreMuto(), attesaMuto: Duration = .seconds(60),
         chiedere: @escaping (Chiamata) -> Bool = { _ in true }) throws {
        cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voce-riunioni-test-\(UUID().uuidString)")
        // A "Trash" that deletes: tests must not fill the real Trash.
        archivio = try ArchivioRiunioni(cartella: cartella, spostaNelCestino: { try FileManager.default.removeItem(at: $0) })
        microfono = FintaTraccia(durata: durataMicrofono, fallisce: microfonoFallisce, sbarra: sbarra)
        sistema = FintaTraccia(durata: durataSistema, fallisce: sistemaFallisce, sbarra: sbarra)
        coordinatore = CoordinatoreRiunioni(microfono: microfono, sistema: sistema, archivio: archivio, attesaRecupero: attesaRecupero,
                                            lettoreMuto: muto, interruttore: interruttore, attesaMuto: attesaMuto)
        coordinatore.chiedere = chiedere
        let avvisi = self.avvisi
        coordinatore.suAvviso = { testo, errore in
            MainActor.assumeIsolated { avvisi.voci.append((testo, errore)) }
        }
    }

    func pulisci() { try? FileManager.default.removeItem(at: cartella) }
}

private func staRegistrando(_ s: StatoRiunioni) -> Bool { if case .registra = s { true } else { false } }
private func chiedeFine(_ s: StatoRiunioni) -> Bool { if case .chiedeFine = s { true } else { false } }

@MainActor private func aspettaChe(_ condizione: () async -> Bool) async {
    for _ in 0..<300 {
        if await condizione() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

// MARK: tests

@MainActor @Suite struct CoordinatoreRiunioniTests {
    @Test func ilMutoDellaChiamataChiudeIlMicrofonoFinoAllaFine() async throws {
        let lettore = FintoMuto(true), interruttore = InterruttoreMuto()
        let b = try Banco(muto: lettore, interruttore: interruttore)
        defer { b.pulisci() }
        let c = b.coordinatore
        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        await c.attendi()
        #expect(c.inMuto == true)
        #expect(interruttore.inMuto)

        await lettore.imposta(false)
        await aspettaChe { c.inMuto == false }
        #expect(!interruttore.inMuto)

        // Button no longer readable: the last state stays.
        await lettore.imposta(true)
        await aspettaChe { c.inMuto == true }
        await lettore.imposta(nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(interruttore.inMuto)

        c.ferma()
        await c.attendi()
        #expect(c.inMuto == nil)
        #expect(!interruttore.inMuto)
    }

    @Test func seIlMutoNonSiLeggeSiRegistraESiAvvisaUnaVolta() async throws {
        let interruttore = InterruttoreMuto()
        let b = try Banco(muto: FintoMuto(nil), interruttore: interruttore, attesaMuto: .milliseconds(10))
        defer { b.pulisci() }
        let c = b.coordinatore
        c.ricevi(.iniziata(meet))
        c.rispondi(registra: true)
        await c.attendi()
        await aspettaChe { !b.avvisi.voci.isEmpty }
        try await Task.sleep(for: .milliseconds(500))
        #expect(b.avvisi.testi == ["Non vedo se sei in muto: registro sempre la tua voce"])
        #expect(!interruttore.inMuto)
        c.ferma()
        await c.attendi()
    }

    @Test func giroCompletoConStessaOrigineEStessaFine() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        await c.attendi()
        #expect(c.stato == .chiede(zoom))

        c.rispondi(registra: true)
        await c.attendi()
        #expect(staRegistrando(c.stato))

        c.ferma()
        await c.attendi()
        #expect(c.stato == .nessuna)

        let originiMicrofono = await b.microfono.origini, originiSistema = await b.sistema.origini
        #expect(originiMicrofono.count == 1)
        #expect(originiMicrofono == originiSistema)
        let fineMicrofono = await b.microfono.fermate, fineSistema = await b.sistema.fermate
        #expect(fineMicrofono.count == 1)
        #expect(fineMicrofono == fineSistema)
        let fileMicrofono = await b.microfono.file, fileSistema = await b.sistema.file
        #expect(fileMicrofono.count == 1)
        #expect(fileMicrofono != fileSistema)

        let salvate = await b.archivio.riunioni()
        #expect(salvate.count == 1)
        #expect(salvate.first?.durata == 7)
        #expect(salvate.first?.app == "Zoom")
        #expect(c.riunioni.map(\.id) == salvate.map(\.id))
        #expect(b.avvisi.testi == ["Riunione salvata"])
        #expect(b.avvisi.errori == [false])
    }

    @Test func noENessunaNuovaDomanda() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: false)
        await c.attendi()
        #expect(c.stato == .nessuna)

        // The same call, still open, isn't asked about again.
        c.ricevi(.iniziata(zoom))
        await c.attendi()
        #expect(c.stato == .nessuna)

        // Ended and restarted: asked again.
        c.ricevi(.finita(zoom))
        c.ricevi(.iniziata(zoom))
        await c.attendi()
        #expect(c.stato == .chiede(zoom))
        #expect(await b.microfono.tentativi == 0)
        #expect(await b.sistema.tentativi == 0)
    }

    @Test func chiamataFinitaMentreChiede() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        await c.attendi()
        #expect(c.stato == .chiede(zoom))
        c.ricevi(.finita(zoom))
        c.rispondi(registra: true)
        await c.attendi()

        #expect(c.stato == .nessuna)
        #expect(await b.microfono.tentativi == 0)
        #expect(await b.archivio.riunioni().isEmpty)
    }

    @Test func fineAutomatica() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        await c.attendi()
        #expect(staRegistrando(c.stato))
        c.ricevi(.finita(zoom))
        await c.attendi()

        #expect(c.stato == .nessuna)
        #expect(await b.microfono.fermate.count == 1)
        #expect(await b.sistema.fermate.count == 1)
        #expect(await b.archivio.riunioni().count == 1)
        #expect(b.avvisi.testi == ["Riunione salvata"])
    }

    @Test func chiamataDiUnAltraAppCheFinisceNonFerma() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        c.ricevi(.iniziata(meet))
        c.ricevi(.finita(meet))
        c.ricevi(.forseFinita(meet))
        await c.attendi()
        #expect(staRegistrando(c.stato))
        #expect(await b.microfono.fermate.isEmpty)

        // The call that ended while recording isn't asked about anymore.
        c.ferma()
        await c.attendi()
        #expect(c.stato == .nessuna)
    }

    @Test func avviataAManoNonSiFermaPerUnaChiamata() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.avviaAMano()
        c.ricevi(.forseFinita(zoom))
        c.ricevi(.finita(zoom))
        await c.attendi()
        #expect(staRegistrando(c.stato))
        #expect(await b.microfono.fermate.isEmpty)

        c.ferma()
        await c.attendi()
        let salvate = await b.archivio.riunioni()
        #expect(salvate.count == 1)
        #expect(salvate.first?.app == nil)
    }

    @Test func chiamataArrivataMentreRegistraSiChiedeDopo() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        c.ricevi(.iniziata(meet))
        await c.attendi()
        #expect(staRegistrando(c.stato))

        c.ferma()
        await c.attendi()
        #expect(c.stato == .chiede(meet))
    }

    @Test func avvioAManoMentreChiedeValeComeSi() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.avviaAMano()
        await c.attendi()
        #expect(staRegistrando(c.stato))
        c.ricevi(.finita(zoom))
        await c.attendi()
        #expect(c.stato == .nessuna)
        #expect(await b.archivio.riunioni().first?.app == "Zoom")
    }

    @Test func chiedeFineNeiDueSensi() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        c.ricevi(.forseFinita(zoom))
        await c.attendi()
        #expect(chiedeFine(c.stato))

        c.rispondiFine(ferma: false)
        await c.attendi()
        #expect(staRegistrando(c.stato))
        #expect(await b.microfono.fermate.isEmpty)

        c.ricevi(.forseFinita(zoom))
        await c.attendi()
        #expect(chiedeFine(c.stato))
        c.rispondiFine(ferma: true)
        await c.attendi()
        #expect(c.stato == .nessuna)
        #expect(await b.microfono.fermate.count == 1)
        #expect(await b.archivio.riunioni().count == 1)
    }

    @Test func chiamataFinitaMentreChiedeFineFerma() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        c.ricevi(.forseFinita(zoom))
        await c.attendi()
        #expect(chiedeFine(c.stato))
        c.ricevi(.finita(zoom))
        await c.attendi()
        #expect(c.stato == .nessuna)
        #expect(await b.archivio.riunioni().count == 1)
    }

    @Test func unaTracciaSola() async throws {
        let soloSistema = try Banco(microfonoFallisce: true)
        defer { soloSistema.pulisci() }
        soloSistema.coordinatore.avviaAMano()
        await soloSistema.coordinatore.attendi()
        #expect(staRegistrando(soloSistema.coordinatore.stato))
        soloSistema.coordinatore.ferma()
        await soloSistema.coordinatore.attendi()
        #expect(soloSistema.avvisi.testi == ["Registro solo gli altri: microfono non disponibile", "Riunione salvata"])
        #expect(soloSistema.avvisi.errori == [true, false])
        #expect(await soloSistema.archivio.riunioni().first?.durata == 7)

        let soloMicrofono = try Banco(sistemaFallisce: true)
        defer { soloMicrofono.pulisci() }
        soloMicrofono.coordinatore.avviaAMano()
        await soloMicrofono.coordinatore.attendi()
        #expect(staRegistrando(soloMicrofono.coordinatore.stato))
        soloMicrofono.coordinatore.ferma()
        await soloMicrofono.coordinatore.attendi()
        #expect(soloMicrofono.avvisi.testi == ["Registro solo te: audio di sistema non disponibile", "Riunione salvata"])
        #expect(await soloMicrofono.archivio.riunioni().first?.durata == 5)
    }

    @Test func laTracciaNonPartitaSiRiprovaConLaStessaOrigine() async throws {
        let b = try Banco(sistemaFallisce: true, attesaRecupero: .milliseconds(10))
        defer { b.pulisci() }
        b.coordinatore.avviaAMano()
        await b.coordinatore.attendi()
        await aspettaChe { await b.sistema.tentativi >= 3 }
        await b.sistema.guarisci()
        await aspettaChe { b.avvisi.testi.contains("Ora registro anche gli altri") }
        #expect(b.avvisi.testi == ["Registro solo te: audio di sistema non disponibile", "Ora registro anche gli altri"])
        #expect(await b.sistema.origini == b.microfono.origini)

        b.coordinatore.ferma()
        await b.coordinatore.attendi()
        #expect(await b.archivio.riunioni().first?.durata == 7)
        let tentativi = await b.sistema.tentativi
        try await Task.sleep(for: .milliseconds(50))
        #expect(await b.sistema.tentativi == tentativi)
    }

    @Test func dopoLaFineNonSiRiprovaPiu() async throws {
        let b = try Banco(microfonoFallisce: true, attesaRecupero: .milliseconds(10))
        defer { b.pulisci() }
        b.coordinatore.avviaAMano()
        await b.coordinatore.attendi()
        await aspettaChe { await b.microfono.tentativi >= 2 }
        b.coordinatore.ferma()
        await b.coordinatore.attendi()
        let tentativi = await b.microfono.tentativi
        await b.microfono.guarisci()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await b.microfono.tentativi == tentativi)
        #expect(b.avvisi.testi.last == "Riunione salvata")
    }

    @Test func nessunaTraccia() async throws {
        let b = try Banco(microfonoFallisce: true, sistemaFallisce: true)
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        await c.attendi()

        #expect(c.stato == .nessuna)
        #expect(b.avvisi.testi == ["Registrazione non riuscita"])
        #expect(b.avvisi.errori == [true])
        #expect(await b.microfono.fermate.count == 1)
        #expect(await b.sistema.fermate.count == 1)
        #expect(await b.archivio.riunioni().isEmpty)
        #expect(c.riunioni.isEmpty)

        // Rejected by the audio, not by the user: the same call isn't asked about again.
        c.ricevi(.iniziata(zoom))
        await c.attendi()
        #expect(c.stato == .nessuna)
    }

    @Test func dueSiRavvicinatiFannoUnaRegistrazione() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        await c.attendi()
        c.rispondi(registra: true)
        c.rispondi(registra: true)
        c.avviaAMano()
        await c.attendi()

        #expect(staRegistrando(c.stato))
        #expect(await b.microfono.tentativi == 1)
        #expect(await b.sistema.tentativi == 1)
        c.ferma()
        await c.attendi()
        #expect(await b.archivio.riunioni().count == 1)
    }

    @Test func fermaEAttendiDuranteLAvvio() async throws {
        let sbarra = Sbarra()
        let b = try Banco(sbarra: sbarra)
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        await aspettaChe { await b.microfono.tentativi == 1 && b.coordinatore.stato == .avvio }
        #expect(c.stato == .avvio)

        let uscita = Task { await b.coordinatore.fermaEAttendi() }
        await sbarra.apri()
        await uscita.value

        #expect(c.stato == .nessuna)
        #expect(await b.microfono.fermate.count == 1)
        #expect(await b.sistema.fermate.count == 1)
        let salvate = await b.archivio.riunioni()
        #expect(salvate.count == 1)
        #expect(salvate.first?.durata == 7)
    }

    @Test func fermaEAttendiSenzaRegistrazioneTornaSubito() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        await c.fermaEAttendi()
        #expect(c.stato == .chiede(zoom))
        #expect(await b.microfono.fermate.isEmpty)
    }

    @Test func registrazioneCortaSiElimina() async throws {
        let b = try Banco(durataMicrofono: 1, durataSistema: 2)
        defer { b.pulisci() }
        let c = b.coordinatore

        c.avviaAMano()
        await c.attendi()
        c.ferma()
        await c.attendi()

        #expect(c.stato == .nessuna)
        #expect(await b.archivio.riunioni().isEmpty)
        #expect(b.avvisi.testi.isEmpty)
    }

    @Test func eventiDelleTracceDiventanoAvvisi() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.avviaAMano()
        await c.attendi()
        await b.microfono.emetti(.muta, avvio: 0)
        await b.sistema.emetti(.muta, avvio: 0)
        await b.microfono.emetti(.persa, avvio: 0)
        await b.sistema.emetti(.persa, avvio: 0)
        await b.microfono.emetti(.ripresa, avvio: 0)
        await b.sistema.emetti(.scritturaFallita, avvio: 0)
        await aspettaChe { b.avvisi.voci.count >= 5 }

        #expect(b.avvisi.testi == [
            "Da 2 minuti non sento gli altri: controlla l'audio",
            "Microfono perso: provo a riprenderlo",
            "Audio di sistema perso: provo a riprenderlo",
            "Registrazione ripresa",
            "Non riesco a scrivere l'audio: controlla il disco",
        ])
        #expect(b.avvisi.errori == [true, true, true, false, true])
        #expect(staRegistrando(c.stato))
    }

    @Test func eventiInRitardoIgnorati() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.avviaAMano()
        await c.attendi()
        c.ferma()
        await c.attendi()

        // After the first meeting ends.
        await b.microfono.emetti(.persa, avvio: 0)
        await b.sistema.emetti(.scritturaFallita, avvio: 0)

        c.avviaAMano()
        await c.attendi()
        // From the first meeting while recording the second.
        await b.sistema.emetti(.muta, avvio: 0)
        await b.microfono.emetti(.ripresa, avvio: 1)
        await aspettaChe { b.avvisi.testi.contains("Registrazione ripresa") }

        #expect(b.avvisi.testi == ["Riunione salvata", "Registrazione ripresa"])
    }

    @Test func nonSiEliminaQuellaInCorso() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.avviaAMano()
        await c.attendi()
        guard case .registra(let inCorso) = c.stato else {
            Issue.record("non registra")
            return
        }
        await c.elimina(inCorso.id)
        #expect(staRegistrando(c.stato))

        c.ferma()
        await c.attendi()
        let salvate = await b.archivio.riunioni()
        #expect(salvate.map(\.id) == [inCorso.id])

        await c.elimina(inCorso.id)
        #expect(await b.archivio.riunioni().isEmpty)
        #expect(c.riunioni.isEmpty)
    }
}

// MARK: calls not asked about

@MainActor @Suite struct CoordinatoreRiunioniSenzaDomandaTests {
    @Test func senzaDomandaLaChiamataRestaNota() async throws {
        let b = try Banco(chiedere: { _ in false })
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        await c.attendi()
        #expect(c.stato == .nessuna)
        #expect(c.chiamataAperta == zoom)
    }

    @Test func senzaDomandaAManoSiLegaAllaChiamataELeggeIlMuto() async throws {
        let lettore = FintoMuto(true), interruttore = InterruttoreMuto()
        let b = try Banco(muto: lettore, interruttore: interruttore, chiedere: { _ in false })
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.avviaAMano()
        await c.attendi()
        #expect(staRegistrando(c.stato))
        #expect(c.inMuto == true)
        #expect(interruttore.inMuto)
        #expect(await lettore.app == [zoom.id])

        c.ferma()
        await c.attendi()
        #expect(await b.archivio.riunioni().first?.app == "Zoom")
    }

    @Test func senzaDomandaLaFineDellaChiamataChiudeQuellaAMano() async throws {
        let b = try Banco(chiedere: { _ in false })
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.avviaAMano()
        c.ricevi(.forseFinita(zoom))
        await c.attendi()
        #expect(chiedeFine(c.stato))

        c.ricevi(.finita(zoom))
        await c.attendi()
        #expect(c.stato == .nessuna)
        #expect(await b.microfono.fermate.count == 1)
        #expect(await b.sistema.fermate.count == 1)
        #expect(await b.archivio.riunioni().count == 1)
        #expect(b.avvisi.testi == ["Riunione salvata"])
    }

    @Test func dopoNonOraAManoSiLegaAllaChiamataAncoraAperta() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: false)
        await c.attendi()
        #expect(c.stato == .nessuna)

        c.avviaAMano()
        await c.attendi()
        #expect(staRegistrando(c.stato))
        c.ricevi(.finita(zoom))
        await c.attendi()
        #expect(c.stato == .nessuna)
        #expect(await b.archivio.riunioni().first?.app == "Zoom")
    }

    @Test func laChiamataApertaELUltimaIniziataTraQuelleAperte() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.ricevi(.finita(zoom))
        await c.attendi()
        #expect(c.chiamataAperta == nil)

        c.ricevi(.iniziata(zoom))
        c.ricevi(.iniziata(meet))
        c.ricevi(.forseFinita(meet))
        await c.attendi()
        #expect(c.chiamataAperta == meet)

        c.ricevi(.finita(meet))
        await c.attendi()
        #expect(c.chiamataAperta == zoom)
    }

    @Test func senzaDomandaPerUnAppLeAltreSiChiedono() async throws {
        let b = try Banco(chiedere: { $0.id != zoom.id })
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        await c.attendi()
        #expect(c.stato == .nessuna)
        c.ricevi(.iniziata(meet))
        await c.attendi()
        #expect(c.stato == .chiede(meet))
    }

    @Test func laChiamataInSospesoNonSiChiedeSeNelFrattempoNonSiVuole() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.ricevi(.iniziata(zoom))
        c.rispondi(registra: true)
        c.ricevi(.iniziata(meet))
        await c.attendi()
        #expect(staRegistrando(c.stato))

        c.chiedere = { _ in false }
        c.ferma()
        await c.attendi()
        #expect(c.stato == .nessuna)
        #expect(c.chiamataAperta == meet)
    }

    @Test func unaChiamataCheNonUsaPiuIlMicrofonoNonLegaLaRegistrazioneAMano() async throws {
        let b = try Banco(chiedere: { _ in false })
        defer { b.pulisci() }
        let c = b.coordinatore
        c.viva = { _ in false }
        c.ricevi(.iniziata(zoom))
        c.avviaAMano()
        await aspettaChe { if case .registra = c.stato { true } else { false } }
        guard case .registra(let riunione) = c.stato else { Issue.record("not recording"); return }
        #expect(riunione.app == nil)
        // The stale call ends: the recording goes on.
        c.ricevi(.finita(zoom))
        try await Task.sleep(for: .milliseconds(80))
        guard case .registra = c.stato else { Issue.record("the recording stopped by itself"); return }
        c.ferma()
        await aspettaChe { c.stato == .nessuna }
    }

    @Test func senzaChiamateAperteAManoRegistraSenzaApp() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore

        c.avviaAMano()
        await c.attendi()
        #expect(staRegistrando(c.stato))
        c.ferma()
        await c.attendi()
        let salvate = await b.archivio.riunioni()
        #expect(salvate.count == 1)
        #expect(salvate.first?.app == nil)
    }
}

// MARK: pill commands

@MainActor @Suite struct CoordinatoreRiunioniComandiTests {
    @Test func pausaERipresaSiSalvanoNellaRiunione() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore
        c.avviaAMano()
        await c.attendi()

        c.pausa()
        await c.attendi()
        #expect(c.inPausa)
        #expect(c.controllo.inPausa)
        try await Task.sleep(for: .milliseconds(30))
        c.riprendi()
        await c.attendi()
        #expect(!c.inPausa)
        #expect(!c.controllo.inPausa)

        c.ferma()
        await c.attendi()
        let pause = try #require(await b.archivio.riunioni().first?.pause)
        #expect(pause.count == 1)
        #expect(pause[0].fine - pause[0].inizio >= 0.02)
    }

    @Test func fermataInPausaChiudeLaPausaASalvataggioFatto() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore
        c.avviaAMano()
        await c.attendi()
        c.pausa()
        await c.attendi()

        c.ferma()
        await c.attendi()
        #expect(!c.inPausa)
        #expect(!c.controllo.inPausa)
        #expect(await b.archivio.riunioni().first?.pause?.count == 1)
        #expect(b.avvisi.testi == ["Riunione salvata"])
    }

    @Test func segnaSalvaIlMomento() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore
        c.avviaAMano()
        await c.attendi()
        c.segna()
        c.segna()
        c.ferma()
        await c.attendi()
        let segni = try #require(await b.archivio.riunioni().first?.segni)
        #expect(segni.count == 2)
        #expect(segni.allSatisfy { $0 >= 0 })
        #expect(segni[0] <= segni[1])
    }

    @Test func eliminaFermaEButtaSenzaSalvare() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore
        var salvate = 0
        c.suSalvata = { salvate += 1 }
        c.avviaAMano()
        await c.attendi()
        c.pausa()
        c.scarta()
        await c.attendi()

        #expect(c.stato == .nessuna)
        #expect(!c.inPausa)
        #expect(await b.archivio.riunioni().isEmpty)
        #expect(c.riunioni.isEmpty)
        #expect(b.avvisi.testi == ["Registrazione eliminata"])
        #expect(salvate == 0)
        #expect(await b.microfono.fermate.count == 1)
    }

    @Test func senzaRegistrazioneIComandiNonFannoNiente() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore
        c.pausa()
        c.segna()
        c.scarta()
        await c.attendi()
        #expect(!c.inPausa)
        #expect(!c.controllo.inPausa)
        #expect(c.stato == .nessuna)
        #expect(await b.archivio.riunioni().isEmpty)
    }

    @Test func unaRegistrazioneNuovaNonParteInPausa() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        let c = b.coordinatore
        c.avviaAMano()
        c.pausa()
        c.ferma()
        c.avviaAMano()
        await c.attendi()
        #expect(staRegistrando(c.stato))
        #expect(!c.inPausa)
        #expect(!c.controllo.inPausa)
        c.ferma()
        await c.attendi()
    }
}

@Suite struct ControlloTracceTests {
    @Test func ilSilenzioEZeroUnaVoceForteVicinaAUno() {
        let c = ControlloTracce()
        c.misura([Int16](repeating: 0, count: 160), traccia: .microfono)
        #expect(c.livello(.microfono) == 0)
        c.misura((0..<1600).map { Int16(16_000 * sin(Double($0) / 5)) }, traccia: .sistema)
        #expect(c.livello(.sistema) > 0.8)
        #expect(c.livello(.microfono) == 0)
        c.azzera()
        #expect(c.livello(.sistema) == 0)
    }
}

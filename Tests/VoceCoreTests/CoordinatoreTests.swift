import ApplicationServices
import Foundation
import Testing
@testable import VoceCore

// MARK: fakes

private actor Cancello {
    private var aperto = false
    private var attese: [CheckedContinuation<Void, Never>] = []
    func aspetta() async {
        if aperto { return }
        await withCheckedContinuation { attese.append($0) }
    }
    func apri() {
        aperto = true
        attese.forEach { $0.resume() }
        attese = []
    }
}

private struct ErroreFinto: Error {}

private enum RispostaFinta: Sendable { case testo(String), errore }

private actor FintoTrascrittore: Trascrittore {
    private var risposte: [RispostaFinta]
    private let cancello: Cancello?
    private let archivio: Archivio?
    private let bloccata: Int
    private(set) var chiamate: [(audio: URL, stile: Stile)] = []
    /// For each call: was the entry already in history?
    private(set) var voceGiaSalvata: [Bool] = []

    /// `cancello` holds only call number `bloccata` (the first if not specified) until it opens.
    init(_ risposte: [RispostaFinta] = [], cancello: Cancello? = nil, archivio: Archivio? = nil, bloccata: Int = 1) {
        self.risposte = risposte; self.cancello = cancello; self.archivio = archivio; self.bloccata = bloccata
    }

    func trascrivi(_ audio: URL, stile: Stile, lingua: String?) async throws -> String {
        chiamate.append((audio, stile))
        if let archivio { voceGiaSalvata.append(!(await archivio.dettature()).isEmpty) }
        if chiamate.count == bloccata, let cancello { await cancello.aspetta() }
        let r: RispostaFinta = risposte.isEmpty ? .testo("ciao") : risposte.removeFirst()
        switch r {
        case .testo(let t): return t
        case .errore: throw ErroreFinto()
        }
    }
}

private actor FintoRegistratore: Registratore {
    var durata: TimeInterval
    private let ritardo: Duration
    private(set) var avvii: [URL] = []
    private(set) var fermate = 0
    private(set) var sovrapposte = 0
    private var attivo = false

    init(durata: TimeInterval = 1, ritardo: Duration = .zero) { self.durata = durata; self.ritardo = ritardo }

    func avvia(su file: URL) async throws {
        if attivo { sovrapposte += 1 }
        attivo = true
        avvii.append(file)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 64).write(to: file)
        if ritardo > .zero { try? await Task.sleep(for: ritardo) }
    }

    func ferma() async throws -> TimeInterval {
        if ritardo > .zero { try? await Task.sleep(for: ritardo) }
        attivo = false
        fermate += 1
        return durata
    }

    func impostaDurata(_ d: TimeInterval) { durata = d }
}

private actor FintoInseritore: Inseritore {
    private(set) var testi: [String] = []
    func inserisci(_ testo: String) async -> EsitoInserimento {
        testi.append(testo)
        return .inserito
    }
}

@MainActor private final class Appunti {
    var testi: [String] = []
}

/// Fake cursor: tests move it between the start and end of the dictation.
@MainActor private final class Cursore {
    var punto: PuntoInserimento? = PuntoInserimento(programma: "prova", processo: 1,
                                                    finestra: AXUIElementCreateApplication(1), campo: nil)
    var invii = 0
}

// MARK: helpers

@MainActor
private struct Banco {
    let cartella: URL
    let archivio: Archivio
    let trascrittore: FintoTrascrittore
    let registratore: FintoRegistratore
    let inseritore = FintoInseritore()
    let appunti = Appunti()
    let cursore = Cursore()
    let coordinatore: Coordinatore

    init(risposte: [RispostaFinta] = [], cancello: Cancello? = nil, durata: TimeInterval = 1,
         ritardo: Duration = .zero, controllaSalvataggio: Bool = false, bloccata: Int = 1, invio: Bool = false) throws {
        cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voce-test-\(UUID().uuidString)")
        archivio = try Archivio(cartella: cartella)
        trascrittore = FintoTrascrittore(risposte, cancello: cancello, archivio: controllaSalvataggio ? archivio : nil,
                                         bloccata: bloccata)
        registratore = FintoRegistratore(durata: durata, ritardo: ritardo)
        let appunti = self.appunti
        let cursore = self.cursore
        coordinatore = Coordinatore(trascrittore: trascrittore, registratore: registratore, inseritore: inseritore,
                                    archivio: archivio, appunti: { appunti.testi.append($0) },
                                    invio: invio ? InvioDopoDettatura(punto: { cursore.punto }, programmi: { ["prova"] },
                                                                      premi: { cursore.invii += 1 }) : nil)
    }

    func pulisci() { try? FileManager.default.removeItem(at: cartella) }
}

private func registra(_ s: StatoDettatura) -> Bool { if case .registra = s { true } else { false } }
private func inErrore(_ s: StatoDettatura) -> Bool { if case .errore = s { true } else { false } }

@MainActor private func finche(_ condizione: () async -> Bool) async {
    for _ in 0..<300 {
        if await condizione() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

// MARK: tests

@MainActor @Suite struct CoordinatoreTests {
    @Test func giroCompleto() async throws {
        let b = try Banco(risposte: [.testo("uso cohere oggi")])
        defer { b.pulisci() }
        try await b.archivio.salva(Dizionario(voci: [VoceDizionario(sentito: "cohere", scritto: "Cohere")]))

        b.coordinatore.tocco()
        await b.coordinatore.attendiComandi()
        #expect(registra(b.coordinatore.stato))
        b.coordinatore.tocco()
        await b.coordinatore.attendi()

        #expect(b.coordinatore.stato == .ferma)
        #expect(await b.inseritore.testi == ["uso Cohere oggi"])
        #expect(await b.trascrittore.chiamate.map { $0.stile } == [.pulito])
        let voci = await b.archivio.dettature()
        #expect(voci.count == 1)
        #expect(voci.first?.testo == "uso Cohere oggi")
        #expect(voci.first?.errore == nil)
        #expect(b.coordinatore.ultime.first?.testo == "uso Cohere oggi")
    }

    @Test func keyPhraseAloneInsertsTheQuickText() async throws {
        let b = try Banco(risposte: [.testo("Firma.")])
        defer { b.pulisci() }
        try await b.archivio.salva(testiRapidi: [TestoRapido(frase: "firma", testo: "Cordiali saluti,\nUfficio")])

        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()

        #expect(await b.inseritore.testi == ["Cordiali saluti,\nUfficio"])
        #expect(await b.archivio.dettature().first?.testo == "Cordiali saluti,\nUfficio")
    }

    @Test func keyPhraseInsideASentenceStaysNormalText() async throws {
        let b = try Banco(risposte: [.testo("metti la firma su cohere")])
        defer { b.pulisci() }
        try await b.archivio.salva(Dizionario(voci: [VoceDizionario(sentito: "cohere", scritto: "Cohere")]))
        try await b.archivio.salva(testiRapidi: [TestoRapido(frase: "firma", testo: "Cordiali saluti")])

        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()

        #expect(await b.inseritore.testi == ["metti la firma su Cohere"])
    }

    @Test func ripetiRimetteLUltimaDettaturaSenzaInvio() async throws {
        let b = try Banco(risposte: [.testo("prima frase"), .testo("seconda frase")], invio: true)
        defer { b.pulisci() }
        // With no dictations there's nothing to put back.
        b.coordinatore.ripeti()
        await b.coordinatore.attendiComandi()
        #expect(await b.inseritore.testi.isEmpty)

        for _ in 0..<2 {
            b.coordinatore.tocco()
            await b.coordinatore.attendiComandi()
            b.coordinatore.tocco()
            await b.coordinatore.attendi()
            // Past the double-tap window: the next tap starts a new dictation.
            try await Task.sleep(for: .seconds(Coordinatore.doppioTocco + 0.1))
        }
        let invii = b.cursore.invii
        b.coordinatore.ripeti()
        await b.coordinatore.attendiComandi()
        let inseriti = await b.inseritore.testi
        #expect(inseriti == ["prima frase", "seconda frase", "seconda frase"])
        #expect(b.cursore.invii == invii)

        // While dictating, nothing is put back.
        b.coordinatore.tocco()
        await b.coordinatore.attendiComandi()
        b.coordinatore.ripeti()
        await b.coordinatore.attendiComandi()
        #expect(await b.inseritore.testi.count == 3)
        b.coordinatore.annulla()
        await b.coordinatore.attendiComandi()
    }

    @Test func invioSeIlCursoreNonSiMuove() async throws {
        let b = try Banco(risposte: [.testo("uno"), .testo("due"), .testo("tre")], invio: true)
        defer { b.pulisci() }
        func detta(prima: @MainActor () -> Void = {}, doppio: Bool = false) async {
            b.coordinatore.tocco()
            await b.coordinatore.attendiComandi()
            prima()
            b.coordinatore.tocco()
            if doppio { b.coordinatore.tocco() }
            await b.coordinatore.attendi()
        }

        await detta()
        #expect(b.cursore.invii == 1)

        // Double tap at the end: only pastes, and no new recording starts.
        await detta(doppio: true)
        #expect(b.cursore.invii == 1)
        #expect(b.coordinatore.stato == .ferma)
        // Once the double-tap time has passed, the key starts dictation again.
        try await Task.sleep(for: .milliseconds(500))

        // Cursor moved during the dictation.
        await detta(prima: {
            b.cursore.punto = PuntoInserimento(programma: "prova", processo: 1,
                                               finestra: AXUIElementCreateApplication(2), campo: nil)
        })
        #expect(b.cursore.invii == 1)
        #expect(await b.inseritore.testi == ["uno", "due", "tre"])
    }

    @Test func tenutaRegistraFinoAlRilascio() async throws {
        let b = try Banco(risposte: [.testo("tenuta")])
        defer { b.pulisci() }
        b.coordinatore.premuto()
        await finche { registra(b.coordinatore.stato) }
        #expect(registra(b.coordinatore.stato))
        b.coordinatore.tenuta()
        await b.coordinatore.attendi()
        #expect(b.coordinatore.stato == .ferma)
        #expect(await b.inseritore.testi == ["tenuta"])
    }

    @Test func scorciatoiaButtaLaRegistrazione() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        b.coordinatore.premuto()
        await finche { registra(b.coordinatore.stato) }
        b.coordinatore.disturbo()
        await b.coordinatore.attendi()
        #expect(b.coordinatore.stato == .ferma)
        #expect(await b.inseritore.testi.isEmpty)
        #expect(await b.archivio.dettature().isEmpty)
    }

    @Test func toccoDopoLaPressioneLasciaAccesoEIlSecondoFerma() async throws {
        let b = try Banco(risposte: [.testo("tocco")])
        defer { b.pulisci() }
        // Slow tap: recording starts on press, release leaves it on.
        b.coordinatore.premuto()
        await finche { registra(b.coordinatore.stato) }
        b.coordinatore.tocco()
        await b.coordinatore.attendiComandi()
        #expect(registra(b.coordinatore.stato))
        // Second tap, quick: press and release before the hold delay fires.
        b.coordinatore.premuto()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()
        try await Task.sleep(for: .milliseconds(250))
        await b.coordinatore.attendi()
        #expect(b.coordinatore.stato == .ferma)
        #expect(await b.inseritore.testi == ["tocco"])
    }

    @Test func laVoceSiSalvaPrimaDellaTrascrizione() async throws {
        let b = try Banco(controllaSalvataggio: true)
        defer { b.pulisci() }
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()
        #expect(await b.trascrittore.voceGiaSalvata == [true])
    }

    @Test func erroreTieneLAudioERiprovaRiesce() async throws {
        let b = try Banco(risposte: [.errore, .testo("riprovato")])
        defer { b.pulisci() }
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()

        #expect(inErrore(b.coordinatore.stato))
        #expect(await b.inseritore.testi.isEmpty)
        let voce = try #require(await b.archivio.dettature().first)
        #expect(voce.errore != nil)
        #expect(voce.testo == nil)
        let audio = try #require(await b.registratore.avvii.first)
        #expect(FileManager.default.fileExists(atPath: audio.path))

        b.coordinatore.riprova(voce.id)
        await b.coordinatore.attendi()

        #expect(b.appunti.testi == ["riprovato"])
        #expect(b.coordinatore.stato == .ferma)
        let rifatta = try #require(await b.archivio.dettature().first)
        #expect(rifatta.testo == "riprovato")
        #expect(rifatta.errore == nil)
        #expect(await b.inseritore.testi.isEmpty)
    }

    @Test func annullaEliminaVoceEAudio() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        b.coordinatore.tocco()
        await b.coordinatore.attendiComandi()
        b.coordinatore.annulla()
        await b.coordinatore.attendi()

        #expect(b.coordinatore.stato == .ferma)
        #expect(await b.registratore.fermate == 1)
        #expect(await b.trascrittore.chiamate.isEmpty)
        #expect(await b.archivio.dettature().isEmpty)
        let audio = try #require(await b.registratore.avvii.first)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func testoVuotoNonLasciaTracce() async throws {
        let b = try Banco(risposte: [.testo("  \n")])
        defer { b.pulisci() }
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()

        #expect(b.coordinatore.stato == .ferma)
        #expect(await b.inseritore.testi.isEmpty)
        #expect(await b.archivio.dettature().isEmpty)
        let audio = try #require(await b.registratore.avvii.first)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func registrazioneTroppoCortaSiScarta() async throws {
        let b = try Banco(durata: 0.2)
        defer { b.pulisci() }
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()

        #expect(b.coordinatore.stato == .ferma)
        #expect(await b.trascrittore.chiamate.isEmpty)
        #expect(await b.archivio.dettature().isEmpty)
        let audio = try #require(await b.registratore.avvii.first)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func treTocchiRapidi() async throws {
        let b = try Banco(ritardo: .milliseconds(50))
        defer { b.pulisci() }
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()

        #expect(await b.registratore.avvii.count == 2)
        #expect(await b.registratore.fermate == 1)
        #expect(await b.registratore.sovrapposte == 0)
        #expect(registra(b.coordinatore.stato))
        #expect(await b.inseritore.testi == ["ciao"])
    }

    @Test func secondaDettaturaDuranteLaTrascrizione() async throws {
        let cancello = Cancello()
        let b = try Banco(risposte: [.testo("uno"), .testo("due")], cancello: cancello)
        defer { b.pulisci() }

        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await finche { await b.trascrittore.chiamate.count == 1 }
        #expect(b.coordinatore.stato == .trascrive)

        b.coordinatore.tocco()
        await b.coordinatore.attendiComandi()
        #expect(registra(b.coordinatore.stato))

        b.coordinatore.tocco()
        await b.coordinatore.attendiComandi()
        #expect(b.coordinatore.stato == .trascrive)
        #expect(await b.inseritore.testi.isEmpty)

        await cancello.apri()
        await b.coordinatore.attendi()

        #expect(await b.inseritore.testi == ["uno", "due"])
        #expect(b.coordinatore.stato == .ferma)
        #expect(await b.archivio.dettature().count == 2)
    }

    @Test func ilSilenzioFerma() async throws {
        let b = try Banco()
        defer { b.pulisci() }
        b.coordinatore.tocco()
        await b.coordinatore.attendiComandi()
        b.coordinatore.silenzioRaggiunto()
        await b.coordinatore.attendi()

        #expect(await b.registratore.fermate == 1)
        #expect(await b.inseritore.testi == ["ciao"])
        #expect(b.coordinatore.stato == .ferma)

        // While idle, silence does nothing.
        b.coordinatore.silenzioRaggiunto()
        await b.coordinatore.attendi()
        #expect(await b.registratore.avvii.count == 1)
    }

    @Test func eliminataDuranteLaTrascrizioneNonRinasce() async throws {
        let cancello = Cancello()
        let b = try Banco(risposte: [.testo("segreto")], cancello: cancello)
        defer { b.pulisci() }
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await finche { await b.trascrittore.chiamate.count == 1 }
        let voce = try #require(await b.archivio.dettature().first)

        await b.coordinatore.elimina(voce.id)
        await cancello.apri()
        await b.coordinatore.attendi()

        #expect(await b.archivio.dettature().isEmpty)
        #expect(b.coordinatore.ultime.isEmpty)
        #expect(await b.inseritore.testi.isEmpty)
        #expect(b.appunti.testi.isEmpty)
        #expect(b.coordinatore.stato == .ferma)
    }

    @Test func eliminataDuranteUnErroreNonRinasce() async throws {
        let cancello = Cancello()
        let b = try Banco(risposte: [.errore], cancello: cancello)
        defer { b.pulisci() }
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await finche { await b.trascrittore.chiamate.count == 1 }
        let voce = try #require(await b.archivio.dettature().first)

        await b.coordinatore.elimina(voce.id)
        await cancello.apri()
        await b.coordinatore.attendi()

        #expect(await b.archivio.dettature().isEmpty)
        #expect(b.coordinatore.stato == .ferma)
    }

    @Test func eliminataDuranteRiprovaNonRinasce() async throws {
        let cancello = Cancello()
        let b = try Banco(risposte: [.errore, .testo("segreto")], cancello: cancello, bloccata: 2)
        defer { b.pulisci() }
        b.coordinatore.tocco()
        b.coordinatore.tocco()
        await b.coordinatore.attendi()
        let voce = try #require(await b.archivio.dettature().first)

        b.coordinatore.riprova(voce.id)
        await finche { await b.trascrittore.chiamate.count == 2 }
        await b.coordinatore.elimina(voce.id)
        await cancello.apri()
        await b.coordinatore.attendi()

        #expect(await b.archivio.dettature().isEmpty)
        #expect(b.appunti.testi.isEmpty)
        #expect(await b.inseritore.testi.isEmpty)
    }
}

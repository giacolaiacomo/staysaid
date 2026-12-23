import Foundation
import Testing
@testable import VoceCore

private struct Guasto: Error {}

private let paroleAltri = [Parola(inizio: 0, fine: 1, testo: "buongiorno"), Parola(inizio: 1, fine: 2, testo: "a tutti")]
private let turniFinti = [Turno(inizio: 0, fine: 2, persona: 0)]
private func paroleTu(_ testo: String) -> [Parola] { [Parola(inizio: 3, fine: 4, testo: testo)] }

/// Returns different words for the system track and for the rest, and counts overlapping calls.
private actor FintoMotore: MotoreRiunioni {
    private(set) var chiamateParole: [URL] = []
    private(set) var chiamateTurni: [URL] = []
    private(set) var massimoInsieme = 0
    private var insieme = 0
    private var errore: (any Error)?
    private var falliscaSe: @Sendable (URL) -> Bool = { _ in true }
    private var turniFalliti = false
    private var testoTu = "ciao"
    private var primaDiParole: (@Sendable () async -> Void)?
    private var altri = paroleAltri
    private var turniDegliAltri = turniFinti

    func fallisci(con errore: any Error, se condizione: @escaping @Sendable (URL) -> Bool = { _ in true }) {
        self.errore = errore; falliscaSe = condizione
    }
    func faiFallireITurni() { turniFalliti = true }
    func cambiaTestoTu(_ testo: String) { testoTu = testo }
    func cambiaAltri(_ parole: [Parola], turni: [Turno]) { altri = parole; turniDegliAltri = turni }
    /// Run once, on the next call to `parole`.
    func allaProssimaParola(_ azione: @escaping @Sendable () async -> Void) { primaDiParole = azione }

    func parole(_ audio: URL) async throws -> [Parola] {
        chiamateParole.append(audio)
        insieme += 1
        massimoInsieme = max(massimoInsieme, insieme)
        defer { insieme -= 1 }
        if let azione = primaDiParole {
            primaDiParole = nil
            await azione()
        }
        await Task.yield()
        if let errore, falliscaSe(audio) { throw errore }
        return audio.lastPathComponent.hasPrefix("sistema") ? altri : paroleTu(testoTu)
    }

    func turni(_ audio: URL) async throws -> [Turno] {
        chiamateTurni.append(audio)
        if turniFalliti { throw ErroreMotore.terminato }
        return turniDegliAltri
    }
}

private struct Separazione: Equatable { let microfono: URL; let sistema: URL; let uscita: URL }

private actor FintoSeparatore: SeparatoreVoce {
    private(set) var chiamate: [Separazione] = []
    private var guasto = false
    func guastati() { guasto = true }

    func separa(microfono: URL, sistema: URL, uscita: URL) async throws {
        chiamate.append(Separazione(microfono: microfono, sistema: sistema, uscita: uscita))
        if guasto { throw Guasto() }
        try ScrittoreWAV.intestazione(byteDati: 0).write(to: uscita)
    }
}

/// Fake compression and expansion: no AAC in the tests.
private actor FintaCompressione {
    private(set) var compressi: [URL] = []
    /// For each compression: whether a text was already in the texts folder.
    private(set) var testoGiaScritto: [Bool] = []
    private(set) var espansi: [URL] = []
    private var guasto = false
    let testi: URL
    init(testi: URL) { self.testi = testi }
    func guastati() { guasto = true }

    func comprimi(_ wav: URL, _ m4a: URL) throws {
        compressi.append(wav)
        let presenti = (try? FileManager.default.contentsOfDirectory(atPath: testi.path)) ?? []
        testoGiaScritto.append(presenti.contains { $0.hasSuffix(".md") })
        if guasto {
            try Data("mezzo".utf8).write(to: m4a)
            throw Guasto()
        }
        try Data("m4a".utf8).write(to: m4a)
    }

    func espandi(_ m4a: URL, _ wav: URL) throws {
        espansi.append(m4a)
        try ScrittoreWAV.intestazione(byteDati: 0).write(to: wav)
    }
}

private struct Avviso: Equatable { let testo: String; let errore: Bool }

@MainActor
private final class Banco {
    let radice: URL
    var cartellaArchivio: URL { radice.appendingPathComponent("archivio", isDirectory: true) }
    var cestino: URL { radice.appendingPathComponent("cestino", isDirectory: true) }
    var testi: URL { radice.appendingPathComponent("testi", isDirectory: true) }
    var temporanea: URL { radice.appendingPathComponent("tmp", isDirectory: true) }

    let archivio: ArchivioRiunioni
    let motore = FintoMotore()
    let separatore = FintoSeparatore()
    let compressione: FintaCompressione
    var trascrizione: TrascrizioneRiunioni!
    var avvisi: [Avviso] = []
    var cambi = 0

    init() throws {
        let fm = FileManager.default
        let radice = fm.temporaryDirectory.appendingPathComponent("trascrizione-\(UUID().uuidString)", isDirectory: true)
        self.radice = radice
        let cestino = radice.appendingPathComponent("cestino", isDirectory: true)
        try fm.createDirectory(at: cestino, withIntermediateDirectories: true)
        try fm.createDirectory(at: radice.appendingPathComponent("tmp", isDirectory: true), withIntermediateDirectories: true)
        archivio = try ArchivioRiunioni(cartella: radice.appendingPathComponent("archivio", isDirectory: true), spostaNelCestino: { url in
            try FileManager.default.moveItem(at: url, to: cestino.appendingPathComponent(url.lastPathComponent))
        })
        let testi = radice.appendingPathComponent("testi", isDirectory: true)
        let compressione = FintaCompressione(testi: testi)
        self.compressione = compressione
        trascrizione = TrascrizioneRiunioni(
            archivio: archivio, motore: motore, separatore: separatore,
            dizionario: { Dizionario(voci: []) }, cartellaTesti: { testi },
            comprimi: { try await compressione.comprimi($0, $1) },
            espandi: { try await compressione.espandi($0, $1) },
            cartellaTemporanea: radice.appendingPathComponent("tmp", isDirectory: true))
        trascrizione.suAvviso = { [weak self] testo, errore in self?.avvisi.append(Avviso(testo: testo, errore: errore)) }
        trascrizione.suCambio = { [weak self] in self?.cambi += 1 }
    }

    func pulisci() { try? FileManager.default.removeItem(at: radice) }

    /// Closed meeting with the given tracks written as WAV.
    func riunione(tracce: Set<Traccia>, inizio: Date = Date(timeIntervalSince1970: 1_800_000_000),
                  durata: TimeInterval = 60) async throws -> Riunione {
        let r = try await archivio.crea(app: "Zoom", inizio: inizio)
        for traccia in tracce {
            var d = ScrittoreWAV.intestazione(byteDati: 3_200)
            d.append(Data(count: 3_200))
            try d.write(to: await archivio.file(per: r.id, traccia: traccia))
        }
        try await archivio.chiudi(r.id, durata: durata)
        return try #require(await stato(r.id))
    }

    func stato(_ id: UUID) async -> Riunione? { await archivio.riunioni().first { $0.id == id } }

    func wav(_ id: UUID, _ traccia: Traccia) async -> URL { await archivio.file(per: id, traccia: traccia) }

    func m4a(_ id: UUID, _ traccia: Traccia) async -> URL {
        await archivio.file(per: id, traccia: traccia).deletingPathExtension().appendingPathExtension("m4a")
    }

    func esiste(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func fileDiTesto() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: testi.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    func temporaneiRimasti() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: temporanea.path)) ?? []
    }

    func giro() async {
        trascrizione.controlla()
        await trascrizione.attendi()
    }
}

private func atteso(_ r: Riunione, tu: [Parola], altri: [Parola], turni: [Turno]?) -> String {
    ComponiRiunione.markdown(r, battute: ComponiRiunione.battute(tu: tu, altri: altri, turni: turni), dizionario: Dizionario(voci: []))
}

private func leggi(_ percorso: String?) throws -> String {
    try String(contentsOf: URL(fileURLWithPath: try #require(percorso)), encoding: .utf8)
}

@MainActor @Test func giroCompletoConContenutoDelFile() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.microfono, .sistema])
    let mic = await b.wav(r.id, .microfono), sis = await b.wav(r.id, .sistema)
    await b.giro()

    let fatta = try #require(await b.stato(r.id))
    #expect(fatta.trascrizione == .fatta)
    #expect(fatta.erroreTrascrizione == nil)
    let percorso = try #require(fatta.testo)
    #expect(URL(fileURLWithPath: percorso).lastPathComponent == ComponiRiunione.nomeFile(r) + ".md")
    #expect(try leggi(percorso) == atteso(r, tu: paroleTu("ciao"), altri: paroleAltri, turni: turniFinti))
    #expect((try FileManager.default.attributesOfItem(atPath: percorso)[.posixPermissions] as? Int) == 0o600)

    let separazioni = await b.separatore.chiamate
    #expect(separazioni.count == 1)
    #expect(separazioni.first?.microfono == mic)
    #expect(separazioni.first?.sistema == sis)
    let uscita = try #require(separazioni.first?.uscita)
    #expect(await b.motore.chiamateParole == [sis, uscita])
    #expect(await b.motore.chiamateTurni == [sis])

    #expect(b.avvisi == [Avviso(testo: "Trascrizione pronta", errore: false)])
    #expect(b.cambi >= 3)
    #expect(b.trascrizione.inCorso == nil)
    #expect(b.temporaneiRimasti().isEmpty)
    #expect(!b.esiste(mic) && !b.esiste(sis))
    let m4aMic = await b.m4a(r.id, .microfono), m4aSis = await b.m4a(r.id, .sistema)
    #expect(b.esiste(m4aMic) && b.esiste(m4aSis))
}

@MainActor @Test func soloMicrofonoSenzaSeparazione() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.microfono])
    let mic = await b.wav(r.id, .microfono)
    await b.giro()

    let fatta = try #require(await b.stato(r.id))
    #expect(fatta.trascrizione == .fatta)
    #expect(await b.separatore.chiamate.isEmpty)
    #expect(await b.motore.chiamateParole == [mic])
    #expect(await b.motore.chiamateTurni.isEmpty)
    #expect(try leggi(fatta.testo) == atteso(r, tu: paroleTu("ciao"), altri: [], turni: nil))
}

@MainActor @Test func soloSistemaSenzaSeparazione() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.sistema])
    let sis = await b.wav(r.id, .sistema)
    await b.giro()

    let fatta = try #require(await b.stato(r.id))
    #expect(fatta.trascrizione == .fatta)
    #expect(await b.separatore.chiamate.isEmpty)
    #expect(await b.motore.chiamateParole == [sis])
    #expect(await b.motore.chiamateTurni == [sis])
    #expect(try leggi(fatta.testo) == atteso(r, tu: [], altri: paroleAltri, turni: turniFinti))
}

@MainActor @Test func turniFallitiVaAvantiSenzaPersone() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.microfono, .sistema])
    await b.motore.faiFallireITurni()
    await b.giro()

    let fatta = try #require(await b.stato(r.id))
    #expect(fatta.trascrizione == .fatta)
    #expect(try leggi(fatta.testo) == atteso(r, tu: paroleTu("ciao"), altri: paroleAltri, turni: nil))
    #expect(b.avvisi.contains(Avviso(testo: "Trascritta senza distinguere le persone", errore: false)))
    #expect(!b.avvisi.contains { $0.errore })
}

@MainActor @Test func separazioneFallitaUsaIlMicrofonoIntero() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.microfono, .sistema])
    let mic = await b.wav(r.id, .microfono), sis = await b.wav(r.id, .sistema)
    await b.separatore.guastati()
    await b.giro()

    let fatta = try #require(await b.stato(r.id))
    #expect(fatta.trascrizione == .fatta)
    #expect(await b.separatore.chiamate.count == 1)
    #expect(await b.motore.chiamateParole == [sis, mic])
    #expect(try leggi(fatta.testo) == atteso(r, tu: paroleTu("ciao"), altri: paroleAltri, turni: turniFinti))
}

@MainActor @Test func motoreFallitoLasciaIWAVENessunFile() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.microfono, .sistema])
    await b.motore.fallisci(con: Guasto())
    await b.giro()

    let fallita = try #require(await b.stato(r.id))
    #expect(fallita.trascrizione == .fallita)
    #expect(fallita.erroreTrascrizione == "Trascrizione non riuscita")
    #expect(fallita.testo == nil)
    #expect(b.fileDiTesto().isEmpty)
    let mic = await b.wav(r.id, .microfono), sis = await b.wav(r.id, .sistema)
    #expect(b.esiste(mic) && b.esiste(sis))
    #expect(await b.compressione.compressi.isEmpty)
    #expect(b.avvisi == [Avviso(testo: "Trascrizione non riuscita", errore: true)])
    #expect(b.temporaneiRimasti().isEmpty)
}

@MainActor @Test func motoreCheNonRisponde() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.sistema])
    await b.motore.fallisci(con: ErroreMotore.tempoScaduto)
    await b.giro()

    #expect(await b.stato(r.id)?.erroreTrascrizione == "Il motore non risponde")
    #expect(b.avvisi == [Avviso(testo: "Il motore non risponde", errore: true)])
    #expect(b.esiste(await b.wav(r.id, .sistema)))
}

@MainActor @Test func senzaTracceAudioMancante() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [])
    await b.giro()

    #expect(await b.stato(r.id)?.trascrizione == .fallita)
    #expect(await b.stato(r.id)?.erroreTrascrizione == "Audio mancante")
    #expect(b.avvisi == [Avviso(testo: "Audio mancante", errore: true)])
    #expect(await b.motore.chiamateParole.isEmpty)
}

@MainActor @Test func cartellaDeiTestiNonScrivibile() async throws {
    let b = try Banco(); defer { b.pulisci() }
    try Data("non una cartella".utf8).write(to: b.testi)
    let r = try await b.riunione(tracce: [.sistema])
    await b.giro()

    let messaggio = "Non riesco a scrivere nella cartella dei testi"
    #expect(await b.stato(r.id)?.trascrizione == .fallita)
    #expect(await b.stato(r.id)?.erroreTrascrizione == messaggio)
    #expect(b.avvisi == [Avviso(testo: messaggio, errore: true)])
    #expect(b.esiste(await b.wav(r.id, .sistema)))
    #expect(await b.compressione.compressi.isEmpty)
}

@MainActor @Test func wavCancellatoSoloDopoTestoECompressione() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.microfono, .sistema])
    let mic = await b.wav(r.id, .microfono), sis = await b.wav(r.id, .sistema)
    await b.giro()

    #expect(Set(await b.compressione.compressi) == [mic, sis])
    #expect(await b.compressione.testoGiaScritto == [true, true])
    #expect(!b.esiste(mic) && !b.esiste(sis))
    let m4a = await b.m4a(r.id, .sistema)
    #expect(try String(contentsOf: m4a, encoding: .utf8) == "m4a")
}

@MainActor @Test func compressioneFallitaLasciaIlWAV() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.sistema])
    await b.compressione.guastati()
    await b.giro()

    #expect(await b.stato(r.id)?.trascrizione == .fatta)
    #expect(b.esiste(await b.wav(r.id, .sistema)))
    #expect(!b.esiste(await b.m4a(r.id, .sistema)))
    #expect(b.avvisi == [Avviso(testo: "Trascrizione pronta", errore: false)])
}

@MainActor @Test func nomeGiaOccupatoNonSovrascrive() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.sistema])
    let nome = ComponiRiunione.nomeFile(r)
    try FileManager.default.createDirectory(at: b.testi, withIntermediateDirectories: true)
    let altrui = b.testi.appendingPathComponent(nome + ".md")
    try Data("di qualcun altro".utf8).write(to: altrui)
    await b.giro()

    let percorso = try #require(await b.stato(r.id)?.testo)
    #expect(URL(fileURLWithPath: percorso).lastPathComponent == nome + " 2.md")
    #expect(try String(contentsOf: altrui, encoding: .utf8) == "di qualcun altro")
    #expect(b.fileDiTesto() == [nome + " 2.md", nome + ".md"].sorted())
}

@MainActor @Test func riprovaRiscriveLoStessoFile() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.microfono, .sistema])
    await b.giro()
    let primo = try #require(await b.stato(r.id)?.testo)

    await b.motore.cambiaTestoTu("di nuovo")
    b.trascrizione.riprova(r.id)
    await b.trascrizione.attendi()

    let rifatta = try #require(await b.stato(r.id))
    #expect(rifatta.trascrizione == .fatta)
    #expect(rifatta.testo == primo)
    #expect(b.fileDiTesto().count == 1)
    #expect(try leggi(primo) == atteso(r, tu: paroleTu("di nuovo"), altri: paroleAltri, turni: turniFinti))
    // The second time the audio was already compressed: it went through expansion.
    #expect(await b.compressione.espansi.count == 2)
    #expect(b.temporaneiRimasti().isEmpty)
}

@MainActor @Test func riprovaConFileModificatoNeCreaUnoNuovo() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.sistema])
    await b.giro()
    let primo = try #require(await b.stato(r.id)?.testo)
    try Data("ritoccato a mano".utf8).write(to: URL(fileURLWithPath: primo))
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: primo)

    b.trascrizione.riprova(r.id)
    await b.trascrizione.attendi()

    let secondo = try #require(await b.stato(r.id)?.testo)
    #expect(secondo != primo)
    #expect(URL(fileURLWithPath: secondo).lastPathComponent == ComponiRiunione.nomeFile(r) + " 2.md")
    #expect(try leggi(primo) == "ritoccato a mano")
    #expect(b.fileDiTesto().count == 2)
}

@MainActor @Test func dueControllaRavvicinatiUnLavoroSolo() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let vecchia = try await b.riunione(tracce: [.sistema], inizio: Date(timeIntervalSince1970: 1_800_000_000))
    let nuova = try await b.riunione(tracce: [.sistema], inizio: Date(timeIntervalSince1970: 1_800_003_600))
    b.trascrizione.controlla()
    b.trascrizione.controlla()
    await b.trascrizione.attendi()
    b.trascrizione.controlla()
    await b.trascrizione.attendi()

    let chiamate = await b.motore.chiamateParole
    let attese = [await b.wav(vecchia.id, .sistema), await b.wav(nuova.id, .sistema)]
    #expect(chiamate == attese)
    #expect(await b.motore.massimoInsieme == 1)
    #expect(await b.stato(vecchia.id)?.trascrizione == .fatta)
    #expect(await b.stato(nuova.id)?.trascrizione == .fatta)
    #expect(b.fileDiTesto().count == 2)
}

@MainActor @Test func unaFallitaNonFermaLaSuccessiva() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let vecchia = try await b.riunione(tracce: [.sistema], inizio: Date(timeIntervalSince1970: 1_800_000_000))
    let nuova = try await b.riunione(tracce: [.sistema], inizio: Date(timeIntervalSince1970: 1_800_003_600))
    let daFallire = await b.archivio.cartella(per: vecchia.id).lastPathComponent
    await b.motore.fallisci(con: Guasto(), se: { $0.path.contains(daFallire) })
    await b.giro()

    #expect(await b.stato(vecchia.id)?.trascrizione == .fallita)
    #expect(await b.stato(nuova.id)?.trascrizione == .fatta)
    #expect(b.avvisi == [Avviso(testo: "Trascrizione non riuscita", errore: true), Avviso(testo: "Trascrizione pronta", errore: false)])

    // A failed one doesn't get back in the queue on its own.
    await b.giro()
    #expect(await b.motore.chiamateParole.count == 2)
}

@MainActor @Test func cortaSaltataEFallitaRiprovabile() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let corta = try await b.riunione(tracce: [.sistema], durata: 2)
    await b.giro()
    #expect(await b.stato(corta.id)?.trascrizione == nil)
    #expect(await b.motore.chiamateParole.isEmpty)

    let r = try await b.riunione(tracce: [.sistema])
    await b.motore.fallisci(con: Guasto())
    await b.giro()
    #expect(await b.stato(r.id)?.trascrizione == .fallita)
    await b.motore.fallisci(con: Guasto(), se: { _ in false })
    b.trascrizione.riprova(r.id)
    await b.trascrizione.attendi()
    #expect(await b.stato(r.id)?.trascrizione == .fatta)
    #expect(await b.stato(r.id)?.erroreTrascrizione == nil)
}

@MainActor @Test func eliminataAMetaSiScarta() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let r = try await b.riunione(tracce: [.sistema])
    let archivio = b.archivio
    await b.motore.allaProssimaParola { _ = try? await archivio.elimina(r.id) }
    await b.giro()

    #expect(await b.stato(r.id) == nil)
    #expect(b.fileDiTesto().isEmpty)
    #expect(b.avvisi.isEmpty)
    #expect(b.temporaneiRimasti().isEmpty)
    #expect(await b.compressione.compressi.isEmpty)
    #expect(b.trascrizione.inCorso == nil)
}

@MainActor @Suite struct NomeRiunioneTests {
    @Test func rinominareDopoLaTrascrizioneSpostaIlFileECambiaIlTitolo() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        let prima = try #require(banco.fileDiTesto().first)
        #expect(prima.hasSuffix("Zoom.md"))

        await banco.trascrizione.rinomina(r.id, nome: "  Acme: settimanale ")
        let dopo = try #require(await banco.stato(r.id))
        #expect(dopo.nome == "Acme: settimanale")
        #expect(dopo.titolo == "Acme: settimanale")
        let file = banco.fileDiTesto()
        #expect(file.count == 1)
        #expect(file[0].hasSuffix("Acme settimanale.md"))
        #expect(file[0].hasPrefix(String(prima.prefix(16))))
        let percorso = try #require(dopo.testo)
        #expect(URL(fileURLWithPath: percorso).lastPathComponent == file[0])
        let testo = try String(contentsOfFile: percorso, encoding: .utf8)
        #expect(testo.hasPrefix("# Acme: settimanale\n"))
        #expect(testo.contains("buongiorno"))
    }

    @Test func ritrascrivereDopoIlNomeRiscriveLoStessoFile() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        await banco.trascrizione.rinomina(r.id, nome: "Budget")
        await banco.motore.cambiaTestoTu("nuovo")
        banco.trascrizione.riprova(r.id)
        await banco.trascrizione.attendi()
        let file = banco.fileDiTesto()
        #expect(file.count == 1)
        #expect(file[0].hasSuffix("Budget.md"))
        let testo = try String(contentsOf: banco.testi.appendingPathComponent(file[0]), encoding: .utf8)
        #expect(testo.hasPrefix("# Budget\n"))
        #expect(testo.contains("nuovo"))
    }

    @Test func ilNomeDatoPrimaDellaTrascrizioneFinisceNelFile() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.trascrizione.rinomina(r.id, nome: "Cliente")
        var trascritte: [UUID] = []
        banco.trascrizione.suTrascritta = { trascritte.append($0) }
        await banco.giro()
        let file = banco.fileDiTesto()
        #expect(file.count == 1)
        #expect(file[0].hasSuffix("Cliente.md"))
        #expect(trascritte == [r.id])
    }

    @Test func unTestoModificatoAManoTieneLeModifiche() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        let vecchio = banco.testi.appendingPathComponent(try #require(banco.fileDiTesto().first))
        let mio = try String(contentsOf: vecchio, encoding: .utf8) + "\nnota mia\n"
        try mio.write(to: vecchio, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: vecchio.path)

        await banco.trascrizione.rinomina(r.id, nome: "Con note")
        let file = banco.fileDiTesto()
        #expect(file.count == 1)
        let testo = try String(contentsOf: banco.testi.appendingPathComponent(file[0]), encoding: .utf8)
        #expect(testo.hasPrefix("# Con note\n"))
        #expect(testo.contains("nota mia"))
        // A new transcription must not overwrite it.
        banco.trascrizione.riprova(r.id)
        await banco.trascrizione.attendi()
        #expect(banco.fileDiTesto().count == 2)
        #expect(try String(contentsOf: banco.testi.appendingPathComponent(file[0]), encoding: .utf8).contains("nota mia"))
    }

    @Test func unaBattutaCorrettaRestaAncheDopoUnaNuovaTrascrizione() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        let file = banco.testi.appendingPathComponent(try #require(banco.fileDiTesto().first))
        let prima = TestoRiunione.leggi(try String(contentsOf: file, encoding: .utf8))
        let battuta = try #require(prima.righe.first { $0.chi != nil })

        #expect(await banco.trascrizione.correggi(r.id, riga: battuta.id, testo: "Testo corretto da me.", chi: "Sara"))
        let dopo = TestoRiunione.leggi(try String(contentsOf: file, encoding: .utf8))
        #expect(dopo.righe.count == prima.righe.count)
        #expect(dopo.righe[battuta.id].testo == "Testo corretto da me.")
        #expect(dopo.righe[battuta.id].chi == "Sara")
        #expect(dopo.righe[battuta.id].tempo == battuta.tempo)
        let permessi = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permessi == 0o600)

        // A new transcription writes another file: the correction stays.
        banco.trascrizione.riprova(r.id)
        await banco.trascrizione.attendi()
        #expect(banco.fileDiTesto().count == 2)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Testo corretto da me."))
    }

    @Test func nomeVuotoTornaAllApp() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.trascrizione.rinomina(r.id, nome: "Uno")
        await banco.trascrizione.rinomina(r.id, nome: "   ")
        let dopo = try #require(await banco.stato(r.id))
        #expect(dopo.nome == nil)
        #expect(dopo.titolo == "Zoom")
    }
}

@MainActor @Suite struct EsitoRiunioneTests {
    @Test func titoloENomiEntranoNelFile() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        let prima = try String(contentsOfFile: try #require(await banco.stato(r.id)?.testo), encoding: .utf8)
        #expect(prima.contains("Riunione: \(r.codice)\n"))
        #expect(prima.contains("**Persona 1:** buongiorno"))

        let fatto = await banco.trascrizione.applica(EsitoRiunione(riunione: r.codice, versione: 1, titolo: "Budget 2027",
                                                                    persone: ["1": "Davide **Di Benedetto**:", "x": "no"]))
        #expect(fatto)
        let dopo = try #require(await banco.stato(r.id))
        #expect(dopo.nome == "Budget 2027")
        #expect(dopo.persone == ["1": "Davide Di Benedetto"])
        let file = banco.fileDiTesto()
        #expect(file.count == 1)
        #expect(file[0].hasSuffix("Budget 2027.md"))
        let testo = try String(contentsOfFile: try #require(dopo.testo), encoding: .utf8)
        #expect(testo.hasPrefix("# Budget 2027\n"))
        #expect(testo.contains("**Davide Di Benedetto:** buongiorno"))
        #expect(testo.contains("**Tu:** ciao"))
        #expect(!testo.contains("Persona 1"))
    }

    @Test func ilNomeDatoAManoNonSiTocca() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        await banco.trascrizione.rinomina(r.id, nome: "Mio")
        await banco.trascrizione.applica(EsitoRiunione(riunione: r.codice, versione: 1, titolo: "Di Capo", persone: ["1": "Marco"]))
        let dopo = try #require(await banco.stato(r.id))
        #expect(dopo.nome == "Mio")
        #expect(dopo.persone == ["1": "Marco"])
    }

    @Test func unaCorrezioneSostituisceIlNomeEUnEsitoVecchioNo() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        await banco.trascrizione.applica(EsitoRiunione(riunione: r.codice, versione: 1, persone: ["1": "Marco"]))
        #expect(await banco.trascrizione.applica(EsitoRiunione(riunione: r.codice, versione: 1, persone: ["1": "Altro"])) == false)
        await banco.trascrizione.applica(EsitoRiunione(riunione: r.codice, versione: 2, persone: ["1": "Davide"]))
        var testo = try String(contentsOfFile: try #require(await banco.stato(r.id)?.testo), encoding: .utf8)
        #expect(testo.contains("**Davide:** buongiorno"))
        #expect(!testo.contains("Marco"))
        // An outcome without people removes them: the label comes back in the text.
        await banco.trascrizione.applica(EsitoRiunione(riunione: r.codice, versione: 3))
        testo = try String(contentsOfFile: try #require(await banco.stato(r.id)?.testo), encoding: .utf8)
        #expect(testo.contains("**Persona 1:** buongiorno"))
    }

    @Test func unaNuovaTrascrizioneTieneINomi() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        await banco.trascrizione.applica(EsitoRiunione(riunione: r.codice, versione: 1, persone: ["1": "Davide"]))
        banco.trascrizione.riprova(r.id)
        await banco.trascrizione.attendi()
        let testo = try String(contentsOfFile: try #require(await banco.stato(r.id)?.testo), encoding: .utf8)
        #expect(testo.contains("**Davide:** buongiorno"))
        #expect(banco.fileDiTesto().count == 1)
    }

    @Test func gliEsitiSiLeggonoDallaCartellaESiTolgono() async throws {
        let banco = try Banco()
        defer { banco.pulisci() }
        let r = try await banco.riunione(tracce: [.microfono, .sistema])
        await banco.giro()
        let cartella = banco.radice.appendingPathComponent("esiti", isDirectory: true)
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        let json = #"{"riunione":"\#(r.codice)","versione":1,"titolo":"Cliente","persone":{"1":"Sara"}}"#
        try Data(json.utf8).write(to: cartella.appendingPathComponent("\(r.codice).json"))
        try Data("rotto".utf8).write(to: cartella.appendingPathComponent("altro.json"))
        try Data(#"{"riunione":"00000000","versione":1}"#.utf8).write(to: cartella.appendingPathComponent("00000000.json"))
        await banco.trascrizione.leggiEsiti(in: cartella)
        let dopo = try #require(await banco.stato(r.id))
        #expect(dopo.nome == "Cliente")
        #expect(dopo.persone == ["1": "Sara"])
        #expect((try FileManager.default.contentsOfDirectory(atPath: cartella.path)).isEmpty)
    }
}

/// A person who speaks for 50 seconds straight: above the minimum for a voice print.
private let paroleLunghe = (0..<50).map { Parola(inizio: Double($0), fine: Double($0 + 1), testo: "parola") }
private let turnoLungo = [Turno(inizio: 0, fine: 50, persona: 0)]

/// Fixed voice prints for each requested person; remembers the WAVs received and whether they existed at that moment.
private actor FintoCalcolatore: CalcolatoreImpronte {
    private(set) var chiamate: [URL] = []
    private(set) var esistevano: [Bool] = []
    private(set) var persone: [[Int]] = []
    private var guasto = false
    private var durante: (@Sendable () async -> Void)?
    func guastati() { guasto = true }
    /// Run once, during the next computation.
    func alProssimoCalcolo(_ azione: @escaping @Sendable () async -> Void) { durante = azione }

    func impronte(wav: URL, tratti: [Int: [TrattoVoce]]) async throws -> [Int: [Float]] {
        chiamate.append(wav)
        esistevano.append(FileManager.default.fileExists(atPath: wav.path))
        persone.append(tratti.keys.sorted())
        if let azione = durante {
            durante = nil
            await azione()
        }
        if guasto { throw Guasto() }
        return tratti.mapValues { _ in [1, 0, 0] }
    }
}

@MainActor @Suite struct VociNelGiroTests {
    private func fileVoci(_ b: Banco, _ id: UUID) async -> URL {
        await b.archivio.cartella(per: id).appendingPathComponent(VociRiunione.nomeFile)
    }

    /// Test bench with a person who speaks enough and the fake calculator on.
    private func bancoConVoci() async throws -> (Banco, FintoCalcolatore) {
        let b = try Banco()
        let calcolatore = FintoCalcolatore()
        await b.motore.cambiaAltri(paroleLunghe, turni: turnoLungo)
        b.trascrizione.calcolatoreImpronte = { calcolatore }
        return (b, calcolatore)
    }

    @Test func senzaCalcolatoreNonNasceIlFileDelleVoci() async throws {
        let (b, calcolatore) = try await bancoConVoci(); defer { b.pulisci() }
        b.trascrizione.calcolatoreImpronte = { nil }
        let r = try await b.riunione(tracce: [.microfono, .sistema])
        await b.giro()
        #expect(await b.stato(r.id)?.trascrizione == .fatta)
        #expect(await calcolatore.chiamate.isEmpty)
        #expect(!b.esiste(await fileVoci(b, r.id)))
    }

    @Test func dopoLaTrascrizioneScriveLeImpronte() async throws {
        let (b, calcolatore) = try await bancoConVoci(); defer { b.pulisci() }
        let r = try await b.riunione(tracce: [.microfono, .sistema])
        let sis = await b.wav(r.id, .sistema)
        await b.giro()
        #expect(await calcolatore.chiamate == [sis])
        // The WAV was still there: compression comes after.
        #expect(await calcolatore.esistevano == [true])
        #expect(await calcolatore.persone == [[1]])
        #expect(!b.esiste(sis))
        let voci = VociRiunione.leggi(in: await b.archivio.cartella(per: r.id))
        #expect(voci == VociRiunione(modello: ImpronteCoreML.nomeModello, impronte: ["1": [1, 0, 0]]))
    }

    @Test func unCalcolatoreCheFallisceNonRovinaLaTrascrizione() async throws {
        let (b, calcolatore) = try await bancoConVoci(); defer { b.pulisci() }
        let r = try await b.riunione(tracce: [.microfono, .sistema])
        // Voice prints from an earlier transcription no longer hold, not even if the new computation fails.
        try VociRiunione(modello: ImpronteCoreML.nomeModello, impronte: ["1": [0, 1, 0]]).scrivi(in: await b.archivio.cartella(per: r.id))
        await calcolatore.guastati()
        await b.giro()
        #expect(await calcolatore.chiamate.count == 1)
        let fatta = try #require(await b.stato(r.id))
        #expect(fatta.trascrizione == .fatta)
        #expect(fatta.erroreTrascrizione == nil)
        #expect(b.avvisi == [Avviso(testo: "Trascrizione pronta", errore: false)])
        #expect(!b.esiste(await fileVoci(b, r.id)))
        #expect(await b.compressione.compressi.count == 2)
    }

    @Test func ilNoNonFaTornareLaProposta() async throws {
        let (b, _) = try await bancoConVoci(); defer { b.pulisci() }
        let nota = try await b.riunione(tracce: [])
        let nuova = try await b.riunione(tracce: [], inizio: Date(timeIntervalSince1970: 1_800_010_000))
        try await b.archivio.registraEsito(nota.id, persone: ["2": "Sara"], versione: 1)
        let cartella = await b.archivio.cartella(per: nuova.id)
        try VociRiunione(modello: ImpronteCoreML.nomeModello, impronte: ["2": [1, 0, 0]]).scrivi(in: await b.archivio.cartella(per: nota.id))
        try VociRiunione(modello: ImpronteCoreML.nomeModello, impronte: ["1": [1, 0, 0]]).scrivi(in: cartella)

        let proposte = await b.trascrizione.proposteVoci(per: nuova.id)
        #expect(proposte.map(\.numero) == [1])
        #expect(proposte.map(\.nome) == ["Sara"])
        await b.trascrizione.rifiutaVoce(nuova.id, numero: 1, nome: "Sara")
        await b.trascrizione.rifiutaVoce(nuova.id, numero: 1, nome: "Sara")
        #expect(await b.trascrizione.proposteVoci(per: nuova.id).isEmpty)
        let voci = try #require(VociRiunione.leggi(in: cartella))
        #expect(voci.rifiutate == ["1": ["Sara"]])
        #expect(voci.impronte == ["1": [1, 0, 0]])
    }

    @Test func confermareDaIlNomeATutteLeBattute() async throws {
        let (b, _) = try await bancoConVoci(); defer { b.pulisci() }
        // A pause of more than 2 seconds: two lines by the same person.
        await b.motore.cambiaAltri([Parola(inizio: 0, fine: 1, testo: "Buongiorno."), Parola(inizio: 6, fine: 7, testo: "Eccoci.")],
                                   turni: [Turno(inizio: 0, fine: 7, persona: 0)])
        let r = try await b.riunione(tracce: [.sistema])
        await b.giro()
        await b.trascrizione.confermaVoce(r.id, numero: 1, nome: "Sara")
        let dopo = try #require(await b.stato(r.id))
        #expect(dopo.persone == ["1": "Sara"])
        let testo = try leggi(dopo.testo)
        #expect(testo.contains("**Sara:** Buongiorno."))
        #expect(testo.contains("**Sara:** Eccoci."))
        #expect(!testo.contains("Persona 1"))
    }

    @Test func cancellaVociToglieTuttiIFile() async throws {
        let (b, _) = try await bancoConVoci(); defer { b.pulisci() }
        let una = try await b.riunione(tracce: [.sistema])
        let due = try await b.riunione(tracce: [.sistema], inizio: Date(timeIntervalSince1970: 1_800_010_000))
        await b.giro()
        let file = [await fileVoci(b, una.id), await fileVoci(b, due.id)]
        let prima = file.map { b.esiste($0) }
        #expect(prima == [true, true])
        await b.trascrizione.cancellaVoci()
        // A file without voice prints remains: it tells recovery not to recompute them.
        let dopo = file.map { VociRiunione.leggi(in: $0.deletingLastPathComponent())?.impronte.isEmpty }
        #expect(dopo == [true, true])
        #expect(await b.stato(una.id)?.trascrizione == .fatta)
    }

    @Test func dimenticareUnaVoceToglieSoloLaSuaImpronta() async throws {
        let (b, _) = try await bancoConVoci(); defer { b.pulisci() }
        let una = try await b.riunione(tracce: [.sistema])
        let due = try await b.riunione(tracce: [.sistema], inizio: Date(timeIntervalSince1970: 1_800_010_000))
        await b.giro()
        for r in [una, due] {
            let cartella = await fileVoci(b, r.id).deletingLastPathComponent()
            try VociRiunione(modello: ImpronteCoreML.nomeModello, impronte: ["1": [1, 0], "2": [0, 1]]).scrivi(in: cartella)
            try await b.archivio.registraEsito(r.id, persone: ["1": "Sara", "2": "Luca"], versione: 1)
        }
        #expect(await b.trascrizione.vociConosciute() == [VoceConosciuta(nome: "Luca", riunioni: 2), VoceConosciuta(nome: "Sara", riunioni: 2)])
        await b.trascrizione.dimenticaVoce("Sara")
        #expect(await b.trascrizione.vociConosciute() == [VoceConosciuta(nome: "Luca", riunioni: 2)])
        let rimaste = VociRiunione.leggi(in: await fileVoci(b, una.id).deletingLastPathComponent())?.impronte.keys.sorted()
        #expect(rimaste == ["2"])
        #expect(await b.stato(una.id)?.persone?["1"] == "Sara")
    }

    @Test func leVociDaConfermareSiRaccolgonoDaTutteLeRiunioni() async throws {
        let (b, _) = try await bancoConVoci(); defer { b.pulisci() }
        let una = try await b.riunione(tracce: [.sistema])
        let due = try await b.riunione(tracce: [.sistema], inizio: Date(timeIntervalSince1970: 1_800_010_000))
        await b.giro()
        for r in [una, due] {
            let cartella = await fileVoci(b, r.id).deletingLastPathComponent()
            try VociRiunione(modello: ImpronteCoreML.nomeModello, impronte: ["1": [1, 0], "2": [0, 1]]).scrivi(in: cartella)
        }
        #expect(await b.trascrizione.vociDaConfermare().isEmpty)
        try await b.archivio.registraEsito(una.id, persone: ["1": "Sara"], versione: 1)
        let attese = await b.trascrizione.vociDaConfermare()
        #expect(attese.map(\.riunione) == [due.id])
        #expect(attese.first?.proposta.numero == 1)
        #expect(attese.first?.proposta.nome == "Sara")
        await b.trascrizione.confermaVoce(due.id, numero: 1, nome: "Sara")
        #expect(await b.trascrizione.vociDaConfermare().isEmpty)
    }

    @Test func leImpronteCancellateNonTornanoConIlRecupero() async throws {
        let (b, calcolatore) = try await bancoConVoci(); defer { b.pulisci() }
        let r = try await b.riunione(tracce: [.sistema])
        await b.giro()
        await b.trascrizione.cancellaVoci()
        let chiamate = await calcolatore.chiamate.count
        b.trascrizione.recuperaVoci()
        await b.trascrizione.attendiRecupero()
        #expect(await calcolatore.chiamate.count == chiamate)
        #expect(VociRiunione.leggi(in: await fileVoci(b, r.id).deletingLastPathComponent())?.impronte.isEmpty == true)
    }

    @Test func cancellareDuranteIlCalcoloNonLasciaImpronte() async throws {
        let (b, calcolatore) = try await bancoConVoci(); defer { b.pulisci() }
        let r = try await b.riunione(tracce: [.sistema])
        await calcolatore.alProssimoCalcolo { @MainActor in await b.trascrizione.cancellaVoci() }
        await b.giro()
        #expect(await calcolatore.chiamate.count == 1)
        #expect(VociRiunione.leggi(in: await fileVoci(b, r.id).deletingLastPathComponent())?.impronte.isEmpty != false)
    }

    @Test func unNomeDatoDuranteIlCalcoloArrivaNelFile() async throws {
        let (b, calcolatore) = try await bancoConVoci(); defer { b.pulisci() }
        let r = try await b.riunione(tracce: [.sistema])
        await calcolatore.alProssimoCalcolo { @MainActor in await b.trascrizione.rinominaPersona(r.id, numero: 1, nome: "Sara") }
        await b.giro()
        let testo = try leggi(await b.stato(r.id)?.testo)
        #expect(testo.contains("**Sara:** parola"))
        #expect(!testo.contains("Persona 1"))
    }

    @Test func ilRecuperoCalcolaLeRiunioniGiaTrascritte() async throws {
        let (b, calcolatore) = try await bancoConVoci(); defer { b.pulisci() }
        b.trascrizione.calcolatoreImpronte = nil
        let r = try await b.riunione(tracce: [.microfono, .sistema])
        await b.giro()
        #expect(!b.esiste(await fileVoci(b, r.id)))

        b.trascrizione.calcolatoreImpronte = { calcolatore }
        b.trascrizione.recuperaVoci()
        await b.trascrizione.attendiRecupero()
        // The track is now an m4a: the calculator gets the expanded WAV, which is then removed.
        let m4a = await b.m4a(r.id, .sistema)
        #expect(await b.compressione.espansi.map(\.path) == [m4a.path])
        #expect(await calcolatore.esistevano == [true])
        #expect(VociRiunione.leggi(in: await b.archivio.cartella(per: r.id))?.impronte == ["1": [1, 0, 0]])
        #expect(b.temporaneiRimasti().isEmpty)

        // Whoever already has the file isn't redone.
        b.trascrizione.recuperaVoci()
        await b.trascrizione.attendiRecupero()
        #expect(await calcolatore.chiamate.count == 1)
    }

    @Test func ilRecuperoSenzaTempiScriveUnFileVuoto() async throws {
        let (b, calcolatore) = try await bancoConVoci(); defer { b.pulisci() }
        b.trascrizione.calcolatoreImpronte = nil
        let r = try await b.riunione(tracce: [.sistema])
        await b.giro()
        let cartella = await b.archivio.cartella(per: r.id)
        try FileManager.default.removeItem(at: cartella.appendingPathComponent(TempiBattuta.nomeFile))
        b.trascrizione.calcolatoreImpronte = { calcolatore }
        b.trascrizione.recuperaVoci()
        await b.trascrizione.attendiRecupero()
        #expect(VociRiunione.leggi(in: cartella) == VociRiunione(modello: ImpronteCoreML.nomeModello))
        #expect(await calcolatore.chiamate.isEmpty)
    }
}

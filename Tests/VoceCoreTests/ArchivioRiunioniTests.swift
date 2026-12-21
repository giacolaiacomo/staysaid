import Foundation
import Testing
@testable import VoceCore

private struct CestinoRotto: Error {}

/// Cartella temporanea con un «Cestino» finto accanto all'archivio.
private struct Banco {
    let radice = FileManager.default.temporaryDirectory.appendingPathComponent("riunioni-\(UUID().uuidString)", isDirectory: true)
    var archivio: URL { radice.appendingPathComponent("archivio", isDirectory: true) }
    var cestino: URL { radice.appendingPathComponent("cestino", isDirectory: true) }

    init() throws {
        try FileManager.default.createDirectory(at: cestino, withIntermediateDirectories: true)
    }

    func pulisci() { try? FileManager.default.removeItem(at: radice) }

    func apri() throws -> ArchivioRiunioni {
        let cestino = self.cestino
        return try ArchivioRiunioni(cartella: archivio, spostaNelCestino: { url in
            try FileManager.default.moveItem(at: url, to: cestino.appendingPathComponent(url.lastPathComponent))
        })
    }

    func apriConCestinoRotto() throws -> ArchivioRiunioni {
        try ArchivioRiunioni(cartella: archivio, spostaNelCestino: { _ in throw CestinoRotto() })
    }
}

/// WAV rimasto aperto: intestazione con lunghezze a zero e `secondi` di dati.
private func scriviWAVAperto(_ url: URL, secondi: Double) throws {
    var d = ScrittoreWAV.intestazione(byteDati: 0)
    d.append(Data(count: Int(secondi * 32_000)))
    try d.write(to: url)
}

private func byteDati(_ url: URL) throws -> UInt32 {
    let d = try Data(contentsOf: url)
    return d.subdata(in: 40..<44).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
}

@Test func creaChiudiERileggiDaUnaIstanzaNuova() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let inizio = Date(timeIntervalSince1970: 1_800_000_000)
    let archivio = try b.apri()
    let r = try await archivio.crea(app: "Zoom", inizio: inizio)
    #expect(r.stato == .inCorso)
    try await archivio.chiudi(r.id, durata: 12.5)
    let riletta = try await b.apri().riunioni()
    #expect(riletta.count == 1)
    #expect(riletta[0].id == r.id)
    #expect(riletta[0].app == "Zoom")
    #expect(riletta[0].durata == 12.5)
    #expect(riletta[0].stato == .completa)
    #expect(riletta[0].inizio == inizio)
}

@Test func nomeCartellaEPermessi() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: nil, inizio: Date())
    let dir = await archivio.cartella(per: r.id)
    let nome = dir.lastPathComponent
    #expect(nome.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}\.\d{2} "#, options: .regularExpression) != nil)
    #expect(nome.hasSuffix(" " + r.id.uuidString.prefix(8)))
    #expect(await archivio.file(per: r.id, traccia: .microfono) == dir.appendingPathComponent("microfono.wav"))
    #expect(await archivio.file(per: r.id, traccia: .sistema) == dir.appendingPathComponent("sistema.wav"))
    let fm = FileManager.default
    #expect((try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int) == 0o700)
    #expect((try fm.attributesOfItem(atPath: dir.appendingPathComponent("riunione.json").path)[.posixPermissions] as? Int) == 0o600)
}

@Test func chiudereUnIdSconosciutoDaErrore() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    await #expect(throws: ErroreArchivioRiunioni.riunioneSconosciuta) { try await archivio.chiudi(UUID(), durata: 1) }
}

@Test func idSconosciutoDaUnPercorsoDentroLArchivioChePerNonEsiste() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let id = UUID()
    let dir = await archivio.cartella(per: id)
    let file = await archivio.file(per: id, traccia: .sistema)
    #expect(dir.path.hasPrefix(b.archivio.path + "/"))
    #expect(file.path.hasPrefix(dir.path + "/"))
    #expect(!FileManager.default.fileExists(atPath: dir.path))
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func ordineDallaPiuRecente() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let vecchia = try await archivio.crea(app: "A", inizio: t)
    let nuova = try await archivio.crea(app: "C", inizio: t.addingTimeInterval(7_200))
    let media = try await archivio.crea(app: "B", inizio: t.addingTimeInterval(3_600))
    for r in [vecchia, nuova, media] { try await archivio.chiudi(r.id, durata: 1) }
    #expect(await archivio.riunioni().map(\.id) == [nuova.id, media.id, vecchia.id])
    #expect(try await b.apri().riunioni().map(\.id) == [nuova.id, media.id, vecchia.id])
}

@Test func riunioneInterrottaSiRiparaConLaDurataPiuLunga() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: "Meet", inizio: Date())
    let mic = await archivio.file(per: r.id, traccia: .microfono)
    let sis = await archivio.file(per: r.id, traccia: .sistema)
    try scriviWAVAperto(mic, secondi: 2)
    try scriviWAVAperto(sis, secondi: 3)

    let nuovo = try b.apri()
    let lista = await nuovo.riunioni()
    #expect(lista.count == 1)
    #expect(lista[0].stato == .interrotta)
    #expect(abs(lista[0].durata - 3) < 0.001)
    #expect(try byteDati(mic) == 64_000)
    #expect(try byteDati(sis) == 96_000)
    // Salvata: una terza apertura la rilegge uguale.
    let ancora = try await b.apri().riunioni()
    #expect(ancora == lista)
}

@Test func conUnSoloWAVSiRiparaQuelloEBasta() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: nil, inizio: Date())
    let sis = await archivio.file(per: r.id, traccia: .sistema)
    try scriviWAVAperto(sis, secondi: 1.5)

    let lista = try await b.apri().riunioni()
    #expect(lista.count == 1)
    #expect(lista[0].stato == .interrotta)
    #expect(abs(lista[0].durata - 1.5) < 0.001)
    #expect(try byteDati(sis) == 48_000)
}

@Test func unWAVCheNonSiRiparaNonFermaLAltro() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: nil, inizio: Date())
    let mic = await archivio.file(per: r.id, traccia: .microfono)
    let sis = await archivio.file(per: r.id, traccia: .sistema)
    // Una cartella al posto del WAV: non si apre in scrittura.
    try FileManager.default.createDirectory(at: mic, withIntermediateDirectories: true)
    try scriviWAVAperto(sis, secondi: 2)

    let lista = try await b.apri().riunioni()
    #expect(lista.count == 1)
    #expect(lista[0].stato == .interrotta)
    #expect(abs(lista[0].durata - 2) < 0.001)
}

@Test func jsonRottoConAudioSiRicostruisceEConservaIlRotto() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: "Teams", inizio: Date())
    let dir = await archivio.cartella(per: r.id)
    let json = dir.appendingPathComponent("riunione.json")
    let mic = await archivio.file(per: r.id, traccia: .microfono)
    try scriviWAVAperto(mic, secondi: 2)
    let guasto = Data("{ non e' json".utf8)
    try guasto.write(to: json)
    let audioPrima = try Data(contentsOf: mic)

    let lista = try await b.apri().riunioni()
    #expect(lista.count == 1)
    #expect(lista[0].stato == .interrotta)
    #expect(lista[0].app == nil)
    #expect(abs(lista[0].durata - 2) < 0.001)

    let contenuto = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    let rotti = contenuto.filter { $0.hasPrefix("riunione.json.rotto-") }
    #expect(rotti.count == 1)
    #expect(try Data(contentsOf: dir.appendingPathComponent(rotti[0])) == guasto)
    #expect(contenuto.contains("riunione.json"))
    // L'audio c'e' ancora, con gli stessi dati (a parte l'intestazione riparata).
    let audioDopo = try Data(contentsOf: mic)
    #expect(audioDopo.count == audioPrima.count)
    #expect(audioDopo.dropFirst(44) == audioPrima.dropFirst(44))
    // Alla riapertura successiva il JSON nuovo si legge senza altri rotti.
    #expect(try await b.apri().riunioni().count == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("riunione.json.rotto-") }.count == 1)
}

@Test func jsonMancanteConAudioSiRicostruisce() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: "Zoom", inizio: Date())
    let dir = await archivio.cartella(per: r.id)
    try scriviWAVAperto(await archivio.file(per: r.id, traccia: .microfono), secondi: 1)
    try FileManager.default.removeItem(at: dir.appendingPathComponent("riunione.json"))

    let lista = try await b.apri().riunioni()
    #expect(lista.count == 1)
    #expect(lista[0].stato == .interrotta)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("riunione.json").path))
}

@Test func cartellaEstraneaSiIgnoraEUnaRottaNonFermaLeAltre() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let buona = try await archivio.crea(app: "Zoom", inizio: Date())
    try await archivio.chiudi(buona.id, durata: 5)
    let fm = FileManager.default
    let estranea = b.archivio.appendingPathComponent("Documenti vari", isDirectory: true)
    try fm.createDirectory(at: estranea, withIntermediateDirectories: true)
    try Data("nota".utf8).write(to: estranea.appendingPathComponent("nota.txt"))
    // JSON rotto e senza audio: non si tocca e non e' una riunione.
    let vuota = b.archivio.appendingPathComponent("2026-01-01 10.00 AAAAAAAA", isDirectory: true)
    try fm.createDirectory(at: vuota, withIntermediateDirectories: true)
    try Data("rotto".utf8).write(to: vuota.appendingPathComponent("riunione.json"))
    // Un file sciolto nella cartella dell'archivio.
    try Data("x".utf8).write(to: b.archivio.appendingPathComponent("sciolto.txt"))

    let lista = try await b.apri().riunioni()
    #expect(lista.map(\.id) == [buona.id])
    #expect(fm.fileExists(atPath: estranea.appendingPathComponent("nota.txt").path))
    #expect(try Data(contentsOf: vuota.appendingPathComponent("riunione.json")) == Data("rotto".utf8))
}

@Test func eliminaPassaDalCestinoERifiutaQuellaInCorso() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let chiusa = try await archivio.crea(app: "Zoom", inizio: Date())
    try await archivio.chiudi(chiusa.id, durata: 4)
    let inCorso = try await archivio.crea(app: "Meet", inizio: Date().addingTimeInterval(60))
    let dirChiusa = await archivio.cartella(per: chiusa.id)
    let dirInCorso = await archivio.cartella(per: inCorso.id)

    await #expect(throws: ErroreArchivioRiunioni.riunioneInCorso) { try await archivio.elimina(inCorso.id) }
    #expect(FileManager.default.fileExists(atPath: dirInCorso.path))
    #expect(await archivio.riunioni().count == 2)

    try await archivio.elimina(chiusa.id)
    #expect(!FileManager.default.fileExists(atPath: dirChiusa.path))
    #expect(FileManager.default.fileExists(atPath: b.cestino.appendingPathComponent(dirChiusa.lastPathComponent).path))
    #expect(await archivio.riunioni().map(\.id) == [inCorso.id])
}

@Test func seIlCestinoNonRispondeNonSiPerdeNiente() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let primo = try b.apri()
    let r = try await primo.crea(app: nil, inizio: Date())
    try await primo.chiudi(r.id, durata: 3)
    let archivio = try b.apriConCestinoRotto()
    let dir = await archivio.cartella(per: r.id)

    await #expect(throws: CestinoRotto.self) { try await archivio.elimina(r.id) }
    #expect(FileManager.default.fileExists(atPath: dir.path))
    #expect(await archivio.riunioni().map(\.id) == [r.id])
}

@Test func spazioELiberoSonoMaggioriDiZero() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: nil, inizio: Date())
    try await archivio.chiudi(r.id, durata: 1)
    try Data(count: 100_000).write(to: await archivio.file(per: r.id, traccia: .microfono))
    #expect(await archivio.spazio() >= 100_000)
    #expect(await archivio.libero() > 0)
}

// MARK: - Trascrizione e audio compresso

/// L'unica riunione vista da un'istanza nuova dell'archivio.
private func unica(_ b: Banco) async throws -> Riunione {
    let lista = try await b.apri().riunioni()
    try #require(lista.count == 1)
    return lista[0]
}

@Test func aggiornaSiRileggeDaUnaIstanzaNuova() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: "Zoom", inizio: Date())
    try await archivio.chiudi(r.id, durata: 10)

    try await archivio.aggiorna(r.id, trascrizione: .fallita, errore: "motore fermo")
    var riletta = try await unica(b)
    #expect(riletta.trascrizione == .fallita)
    #expect(riletta.erroreTrascrizione == "motore fermo")
    #expect(riletta.testo == nil)

    try await archivio.aggiorna(r.id, trascrizione: .fatta, testo: "/Users/prova/Riunioni/zoom.md")
    riletta = try await unica(b)
    #expect(riletta.trascrizione == .fatta)
    #expect(riletta.testo == "/Users/prova/Riunioni/zoom.md")
    #expect(riletta.erroreTrascrizione == nil)

    // testo nil conserva il percorso che c'era.
    try await archivio.aggiorna(r.id, trascrizione: .daFare)
    riletta = try await unica(b)
    #expect(riletta.trascrizione == .daFare)
    #expect(riletta.testo == "/Users/prova/Riunioni/zoom.md")
    #expect(riletta.stato == .completa)
    #expect(riletta.durata == 10)
    #expect(await archivio.riunioni() == [riletta])
}

@Test func aggiornareUnIdSconosciutoDaErrore() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    await #expect(throws: ErroreArchivioRiunioni.riunioneSconosciuta) {
        try await archivio.aggiorna(UUID(), trascrizione: .fatta)
    }
}

@Test func aggiornaCheNonSalvaNonCambiaNiente() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let fm = FileManager.default
    let archivio = try b.apri()
    let r = try await archivio.crea(app: nil, inizio: Date())
    try await archivio.chiudi(r.id, durata: 5)
    let dir = await archivio.cartella(per: r.id)
    // Cartella in sola lettura: il JSON non si riscrive.
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }

    await #expect(throws: (any Error).self) {
        try await archivio.aggiorna(r.id, trascrizione: .fatta, testo: "/x.md", errore: nil)
    }
    let inMemoria = await archivio.riunioni()
    #expect(inMemoria.count == 1)
    #expect(inMemoria.first?.trascrizione == nil)
    #expect(inMemoria.first?.testo == nil)
}

@Test func trascrizioneInCorsoAllaRiaperturaDiventaDaFare() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: "Meet", inizio: Date())
    try await archivio.chiudi(r.id, durata: 7)
    try await archivio.aggiorna(r.id, trascrizione: .inCorso, testo: "/vecchio.md")
    let dir = await archivio.cartella(per: r.id)

    let riaperta = try await unica(b)
    #expect(riaperta.trascrizione == .daFare)
    #expect(riaperta.stato == .completa)
    #expect(riaperta.testo == "/vecchio.md")
    // Salvata sul disco.
    let dati = try Data(contentsOf: dir.appendingPathComponent("riunione.json"))
    #expect(try JSONDecoder().decode(Riunione.self, from: dati).trascrizione == .daFare)
}

@Test func audioPreferisceIlWAVAllM4A() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: nil, inizio: Date())
    try await archivio.chiudi(r.id, durata: 1)
    let dir = await archivio.cartella(per: r.id)
    let wav = await archivio.file(per: r.id, traccia: .microfono)
    let m4a = dir.appendingPathComponent("microfono.m4a")

    #expect(await archivio.audio(per: r.id, traccia: .microfono) == nil)
    try Data("compresso".utf8).write(to: m4a)
    #expect(await archivio.audio(per: r.id, traccia: .microfono) == m4a)
    // Un WAV con la sola intestazione conta come mancante.
    try ScrittoreWAV.intestazione(byteDati: 0).write(to: wav)
    #expect(await archivio.audio(per: r.id, traccia: .microfono) == m4a)
    try scriviWAVAperto(wav, secondi: 1)
    #expect(await archivio.audio(per: r.id, traccia: .microfono) == wav)
    try FileManager.default.removeItem(at: m4a)
    #expect(await archivio.audio(per: r.id, traccia: .microfono) == wav)

    #expect(await archivio.audio(per: r.id, traccia: .sistema) == nil)
    #expect(await archivio.audio(per: UUID(), traccia: .microfono) == nil)
}

@Test func soloM4AEJSONBuonoRestaComE() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: "Zoom", inizio: Date())
    try await archivio.chiudi(r.id, durata: 3)
    try await archivio.aggiorna(r.id, trascrizione: .fatta, testo: "/zoom.md")
    let dir = await archivio.cartella(per: r.id)
    let json = dir.appendingPathComponent("riunione.json")
    let m4a = dir.appendingPathComponent("sistema.m4a")
    try Data("compresso".utf8).write(to: m4a)
    let prima = await archivio.riunioni()
    let jsonPrima = try Data(contentsOf: json)

    let nuovo = try b.apri()
    #expect(await nuovo.riunioni() == prima)
    #expect(try Data(contentsOf: json) == jsonPrima)
    // La cartella temporanea si legge come /private/var: si confrontano i percorsi risolti.
    #expect(await nuovo.audio(per: r.id, traccia: .sistema)?.resolvingSymlinksInPath() == m4a.resolvingSymlinksInPath())
}

@Test func jsonMancanteConSoloM4ASiRicostruisceConLaSuaDurata() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let archivio = try b.apri()
    let r = try await archivio.crea(app: "Zoom", inizio: Date())
    try await archivio.chiudi(r.id, durata: 3)
    let dir = await archivio.cartella(per: r.id)
    let sorgente = b.radice.appendingPathComponent("sorgente.wav")
    try scriviWAVAperto(sorgente, secondi: 3)
    let m4a = dir.appendingPathComponent("sistema.m4a")
    try await AudioCompresso.comprimi(sorgente, in: m4a)
    try FileManager.default.removeItem(at: dir.appendingPathComponent("riunione.json"))

    let nuovo = try b.apri()
    let lista = await nuovo.riunioni()
    #expect(lista.count == 1)
    #expect(lista.first?.stato == .interrotta)
    #expect(abs((lista.first?.durata ?? 0) - 3) <= 0.2)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("riunione.json").path))
    if let id = lista.first?.id {
        // La cartella temporanea si legge come /private/var: si confrontano i percorsi risolti.
    #expect(await nuovo.audio(per: id, traccia: .sistema)?.resolvingSymlinksInPath() == m4a.resolvingSymlinksInPath())
        #expect(await nuovo.audio(per: id, traccia: .microfono) == nil)
    }
    // Alla riapertura successiva si rilegge uguale.
    #expect(try await b.apri().riunioni() == lista)
}

@Test func jsonDellaVersionePrecedenteSiLeggeAncora() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let dir = b.archivio.appendingPathComponent("2026-01-01 10.00 12345678", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let id = UUID()
    let vecchio = #"{"app":"Zoom","durata":12.5,"id":"\#(id.uuidString)","inizio":800000000,"stato":"completa"}"#
    try Data(vecchio.utf8).write(to: dir.appendingPathComponent("riunione.json"))

    let r = try await unica(b)
    #expect(r.id == id)
    #expect(r.app == "Zoom")
    #expect(r.durata == 12.5)
    #expect(r.stato == .completa)
    #expect(r.inizio == Date(timeIntervalSinceReferenceDate: 800_000_000))
    #expect(r.trascrizione == nil)
    #expect(r.testo == nil)
    #expect(r.erroreTrascrizione == nil)
}

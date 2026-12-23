import Foundation
import Testing
@testable import VoceCore

private func cartellaTemporanea() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("voce-test-\(UUID().uuidString)", isDirectory: true)
}

private func giorniFa(_ n: Double, da adesso: Date) -> Date { adesso.addingTimeInterval(-n * 86_400) }

@Test func archivioSalvaERileggeDaNuovaIstanza() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let d = Dettatura(data: Date(timeIntervalSince1970: 1_000_000), durata: 3.5, testo: "ciao", audio: nil, errore: nil)
    let archivio = try Archivio(cartella: cartella)
    try await archivio.salva(d)
    try await archivio.salva(Dizionario(voci: [VoceDizionario(sentito: "nya", scritto: "NYA")]))

    let altra = try Archivio(cartella: cartella)
    let lette = await altra.dettature()
    #expect(lette.count == 1)
    #expect(lette.first?.id == d.id)
    #expect(lette.first?.testo == "ciao")
    #expect(lette.first?.data == d.data)
    let voci = await altra.dizionario().voci
    #expect(voci.count == 1)
    #expect(voci.first?.scritto == "NYA")
}

@Test func archivioCreaCartellaRiservata() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let archivio = try Archivio(cartella: cartella)
    let permessi = try FileManager.default.attributesOfItem(atPath: cartella.path)[.posixPermissions] as? Int
    #expect(permessi == 0o700)
    let audio = await archivio.fileAudio(per: UUID())
    #expect(audio.deletingLastPathComponent().lastPathComponent == "audio")
    #expect(audio.pathExtension == "wav")
}

@Test func archivioAggiornaSeLIdEsisteGia() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let archivio = try Archivio(cartella: cartella)
    var d = Dettatura(data: Date(), durata: 1)
    try await archivio.salva(d)
    d.testo = "dopo la trascrizione"
    try await archivio.salva(d)

    let lette = await archivio.dettature()
    #expect(lette.count == 1)
    #expect(lette.first?.testo == "dopo la trascrizione")
}

@Test func archivioDallaPiuRecente() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let archivio = try Archivio(cartella: cartella)
    let adesso = Date()
    let vecchia = Dettatura(data: giorniFa(2, da: adesso), durata: 1, testo: "vecchia")
    let nuova = Dettatura(data: adesso, durata: 1, testo: "nuova")
    let mezzo = Dettatura(data: giorniFa(1, da: adesso), durata: 1, testo: "mezzo")
    for d in [vecchia, nuova, mezzo] { try await archivio.salva(d) }

    #expect(await archivio.dettature().map(\.testo) == ["nuova", "mezzo", "vecchia"])
}

@Test func archivioEliminaVoceEAudio() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let archivio = try Archivio(cartella: cartella)
    let d = Dettatura(data: Date(), durata: 1, testo: "x")
    let file = await archivio.fileAudio(per: d.id)
    try Data([0]).write(to: file)
    try await archivio.salva(d)

    try await archivio.elimina(d.id)
    #expect(await archivio.dettature().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func archivioConservaIlJSONRotto() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
    let rotto = Data("{ non e' json".utf8)
    try rotto.write(to: cartella.appendingPathComponent("dettature.json"))
    try rotto.write(to: cartella.appendingPathComponent("dizionario.json"))

    let archivio = try Archivio(cartella: cartella)
    #expect(await archivio.dettature().isEmpty)
    #expect(await archivio.dizionario().voci.isEmpty)

    let nomi = try FileManager.default.contentsOfDirectory(atPath: cartella.path)
    let dettatureRotto = nomi.filter { $0.hasPrefix("dettature.json.rotto-") }
    let dizionarioRotto = nomi.filter { $0.hasPrefix("dizionario.json.rotto-") }
    #expect(dettatureRotto.count == 1)
    #expect(dizionarioRotto.count == 1)
    #expect(try Data(contentsOf: cartella.appendingPathComponent(dettatureRotto[0])) == rotto)
    #expect(!FileManager.default.fileExists(atPath: cartella.appendingPathComponent("dettature.json").path))

    // Restarts empty but can be written to.
    try await archivio.salva(Dettatura(data: Date(), durata: 1, testo: "ok"))
    #expect(await archivio.dettature().count == 1)
}

@Test func quickTextsAreReadBackOnReopen() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let rapido = TestoRapido(frase: "firma", testo: "Cordiali saluti,\nUfficio")
    let archivio = try Archivio(cartella: cartella)
    try await archivio.salva(testiRapidi: [rapido])
    #expect(await archivio.testiRapidi() == [rapido])

    let altra = try Archivio(cartella: cartella)
    #expect(await altra.testiRapidi() == [rapido])
}

@Test func missingQuickTextsFileLeavesDictionaryReadable() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let archivio = try Archivio(cartella: cartella)
    try await archivio.salva(Dizionario(voci: [VoceDizionario(sentito: "nya", scritto: "NYA")]))

    let altra = try Archivio(cartella: cartella)
    #expect(await altra.testiRapidi().isEmpty)
    #expect(await altra.dizionario().voci.map(\.scritto) == ["NYA"])
}

@Test func brokenQuickTextsFileIsSetAside() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
    let rotto = Data("{ non e' json".utf8)
    try rotto.write(to: cartella.appendingPathComponent("testi-rapidi.json"))

    let archivio = try Archivio(cartella: cartella)
    #expect(await archivio.testiRapidi().isEmpty)
    let nomi = try FileManager.default.contentsOfDirectory(atPath: cartella.path)
    #expect(nomi.filter { $0.hasPrefix("testi-rapidi.json.rotto-") }.count == 1)
    #expect(!nomi.contains("testi-rapidi.json"))
}

@Test func pulisciAudioCancellaGliAudioVecchiETieneIlTesto() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let archivio = try Archivio(cartella: cartella)
    let adesso = Date()
    let vecchia = Dettatura(data: giorniFa(10, da: adesso), durata: 1, testo: "da tenere", audio: "x")
    let recente = Dettatura(data: giorniFa(1, da: adesso), durata: 1, testo: "recente", audio: "y")
    let fileVecchia = await archivio.fileAudio(per: vecchia.id)
    let fileRecente = await archivio.fileAudio(per: recente.id)
    try Data([0]).write(to: fileVecchia)
    try Data([0]).write(to: fileRecente)
    try await archivio.salva(vecchia)
    try await archivio.salva(recente)

    let n = try await archivio.pulisciAudio(oltre: 7, adesso: adesso)
    #expect(n == 1)
    #expect(!FileManager.default.fileExists(atPath: fileVecchia.path))
    #expect(FileManager.default.fileExists(atPath: fileRecente.path))

    let lette = await archivio.dettature()
    let v = try #require(lette.first { $0.id == vecchia.id })
    #expect(v.testo == "da tenere")
    #expect(v.audio == nil)
    #expect(lette.first { $0.id == recente.id }?.audio == "y")

    // Also after reopening.
    let altra = try Archivio(cartella: cartella)
    #expect(await altra.dettature().first { $0.id == vecchia.id }?.audio == nil)
    #expect(try await altra.pulisciAudio(oltre: 7, adesso: adesso) == 0)
}

@Test func pulisciAudioNonTocchaUnaDettaturaSenzaTesto() async throws {
    let cartella = cartellaTemporanea()
    defer { try? FileManager.default.removeItem(at: cartella) }
    let archivio = try Archivio(cartella: cartella)
    let adesso = Date()
    let senzaTesto = Dettatura(data: giorniFa(30, da: adesso), durata: 1, testo: nil, audio: "z", errore: "motore non disponibile")
    let file = await archivio.fileAudio(per: senzaTesto.id)
    try Data([0]).write(to: file)
    try await archivio.salva(senzaTesto)

    let n = try await archivio.pulisciAudio(oltre: 7, adesso: adesso)
    #expect(n == 0)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(await archivio.dettature().first?.audio == "z")
}

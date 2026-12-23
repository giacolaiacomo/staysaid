import Foundation
import Testing
@testable import VoceCore

private struct NienteMotore: MotoreRiunioni {
    func parole(_ audio: URL) async throws -> [Parola] { [] }
    func turni(_ audio: URL) async throws -> [Turno] { [] }
}

private struct NienteSeparatore: SeparatoreVoce {
    func separa(microfono: URL, sistema: URL, uscita: URL) async throws {}
}

/// A person who gets a name in the transcript gets it in the recap too.
@MainActor @Suite final class RecapRinominaTests {
    private let radice: URL
    private let archivio: ArchivioRiunioni
    private let trascrizione: TrascrizioneRiunioni

    init() throws {
        let radice = FileManager.default.temporaryDirectory.appendingPathComponent("recap-rinomina-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: radice, withIntermediateDirectories: true)
        self.radice = radice
        let archivio = try ArchivioRiunioni(cartella: radice.appendingPathComponent("archivio", isDirectory: true))
        self.archivio = archivio
        trascrizione = TrascrizioneRiunioni(archivio: archivio, motore: NienteMotore(), separatore: NienteSeparatore(),
                                            dizionario: { Dizionario(voci: []) }, cartellaTesti: { radice })
    }

    deinit { try? FileManager.default.removeItem(at: radice) }

    /// A meeting already transcribed, with «Persona 1» in its text.
    private func riunioneTrascritta() async throws -> (id: UUID, cartella: URL, testo: TestoRiunione) {
        let r = try await archivio.crea(app: "Zoom", inizio: Date(timeIntervalSince1970: 1_800_000_000))
        try await archivio.chiudi(r.id, durata: 60)
        let markdown = "# Riunione su Zoom\n\nRiunione: \(r.codice)\n\n[00:05] **Tu:** Chi manda il preventivo?\n[00:09] **Persona 1:** Lo mando io.\n"
        let file = radice.appendingPathComponent("riunione.md")
        try markdown.write(to: file, atomically: true, encoding: .utf8)
        try await archivio.aggiorna(r.id, trascrizione: .fatta, testo: file.path)
        return (r.id, await archivio.cartella(per: r.id), TestoRiunione.leggi(markdown))
    }

    @Test func ilNomeDatoAUnaPersonaArrivaNelRecap() async throws {
        let (id, cartella, testo) = try await riunioneTrascritta()
        let impronta = RecapRiunione.impronta(di: testo)
        try RecapRiunione(autore: .mac(modello: "Finto"),
                          punti: [PuntoRecap(tipo: .compito, testo: "Persona 1 manda il preventivo", chi: "Persona 1", riga: 1, secondi: 9)],
                          impronta: impronta).scrivi(in: cartella)

        await trascrizione.rinominaPersona(id, numero: 1, nome: "Marta")

        let recap = try #require(RecapRiunione.leggi(in: cartella))
        #expect(recap.punti.map(\.chi) == ["Marta"])
        #expect(recap.punti.map(\.testo) == ["Marta manda il preventivo"])
        #expect(recap.impronta == impronta)
        let percorso = try #require(await archivio.riunioni().first { $0.id == id }?.testo)
        let dopo = TestoRiunione.leggi(try String(contentsOfFile: percorso, encoding: .utf8))
        #expect(dopo.persone == ["Tu", "Marta"])
        #expect(RecapRiunione.impronta(di: dopo) == impronta)
    }

    @Test func senzaRecapNonNeNasceUno() async throws {
        let (id, cartella, _) = try await riunioneTrascritta()
        await trascrizione.rinominaPersona(id, numero: 1, nome: "Marta")
        #expect(await archivio.riunioni().first { $0.id == id }?.persone == ["1": "Marta"])
        #expect(!FileManager.default.fileExists(atPath: cartella.appendingPathComponent(RecapRiunione.nomeFile).path))
    }
}

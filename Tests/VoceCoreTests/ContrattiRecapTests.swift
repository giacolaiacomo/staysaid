import Foundation
import Testing
import VoceCore

@Suite struct ContrattiRecapTests {
    private func cartella() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let base = RecapRiunione(
            creato: Date(timeIntervalSince1970: 1_800_000_000), autore: .mac(modello: "Gemma 4 E4B"),
            punti: [
                PuntoRecap(tipo: .compito, testo: "Persona 1 manda il preventivo a Persona 12.", chi: "Persona 1", riga: 4, secondi: 31),
                PuntoRecap(tipo: .decisione, testo: "Il sito esce a marzo.", riga: 9, secondi: 80, daControllare: true),
            ],
            riassunto: "Persona 1 ha chiuso il preventivo.", impronta: "abc")

    @Test func siScriveESiRilegge() throws {
        let dove = try cartella()
        try base.scrivi(in: dove)
        #expect(RecapRiunione.leggi(in: dove) == base)
        let permessi = try FileManager.default.attributesOfItem(atPath: dove.appendingPathComponent(RecapRiunione.nomeFile).path)[.posixPermissions] as? Int
        #expect(permessi == 0o600)
        RecapRiunione.cancella(in: dove)
        #expect(RecapRiunione.leggi(in: dove) == nil)
    }

    @Test func rinominaLaPersonaInteraENonUnPezzo() {
        let nuovo = base.rinominato(da: "Persona 1", a: "Marta")
        #expect(nuovo.punti[0].chi == "Marta")
        #expect(nuovo.punti[0].testo == "Marta manda il preventivo a Persona 12.")
        #expect(nuovo.riassunto == "Marta ha chiuso il preventivo.")
        #expect(nuovo.punti[1] == base.punti[1])
        #expect(base.rinominato(da: "", a: "Marta") == base)
    }

    @Test func limprontaSegueLeParoleENonINomi() {
        let prima = TestoRiunione.leggi("[00:01] **Persona 1:** Facciamo trecento copie.\n\n[00:05] **Tu:** Va bene.\n")
        let rinominata = TestoRiunione.leggi("[00:01] **Marta:** Facciamo trecento copie.\n\n[00:05] **Tu:** Va bene.\n")
        let corretta = TestoRiunione.leggi("[00:01] **Persona 1:** Facciamo duecento copie.\n\n[00:05] **Tu:** Va bene.\n")
        #expect(!prima.righe.isEmpty)
        #expect(RecapRiunione.impronta(di: prima) == RecapRiunione.impronta(di: rinominata))
        #expect(RecapRiunione.impronta(di: prima) != RecapRiunione.impronta(di: corretta))
    }

    @Test func ilModelloPropostoSegueLaMemoria() {
        #expect(ModelliRecap.proposto(ramGB: 8) == ModelliRecap.leggero)
        #expect(ModelliRecap.proposto(ramGB: 16) == ModelliRecap.preciso)
        #expect(ModelliRecap.proposto(ramGB: 24) == ModelliRecap.preciso)
        let modelli = ModelliRecap.tutti(in: URL(fileURLWithPath: "/tmp/modelli"))
        #expect(modelli.map(\.id) == [ModelliRecap.preciso, ModelliRecap.leggero])
        #expect(modelli.allSatisfy { $0.file.sha256.count == 64 && $0.file.indirizzo.scheme == "https" })
    }
}

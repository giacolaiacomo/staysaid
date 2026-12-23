import Foundation
import Testing
import VoceCore

@Suite struct VociRiunioneTests {
    private func cartella() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func riunione(_ persone: [String: String]? = nil) -> Riunione {
        var riunione = Riunione(inizio: Date(), app: nil)
        riunione.persone = persone
        return riunione
    }

    private func battuta(_ parlante: Parlante, _ inizio: TimeInterval, _ fine: TimeInterval) -> Battuta {
        Battuta(parlante: parlante, inizio: inizio, fine: fine, testo: "ciao")
    }

    private func tratto(_ inizio: TimeInterval, _ fine: TimeInterval) -> TrattoVoce {
        TrattoVoce(inizio: inizio, fine: fine)
    }

    // MARK: files

    @Test func scriveRileggeECancella() throws {
        let dove = try cartella()
        defer { try? FileManager.default.removeItem(at: dove) }
        #expect(VociRiunione.leggi(in: dove) == nil)

        let voci = VociRiunione(modello: "m1", impronte: ["1": [1, 0, 0.5]], rifiutate: ["1": ["Sara"]])
        try voci.scrivi(in: dove)
        #expect(VociRiunione.leggi(in: dove) == voci)

        let file = dove.appendingPathComponent(VociRiunione.nomeFile)
        let permessi = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(permessi?.intValue == 0o600)

        VociRiunione.cancella(in: dove)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        VociRiunione.cancella(in: dove)
    }

    // MARK: similarity

    @Test func somiglianzaTraImpronte() {
        #expect(abs(ConfrontoVoci.somiglianza([1, 2, 3], [1, 2, 3]) - 1) < 0.0001)
        #expect(ConfrontoVoci.somiglianza([1, 0], [0, 1]) == 0)
        #expect(ConfrontoVoci.somiglianza([1, 0], [1, 0, 0]) == 0)
        #expect(ConfrontoVoci.somiglianza([], []) == 0)
        #expect(ConfrontoVoci.somiglianza([0, 0], [1, 0]) == 0)
    }

    // MARK: stretches

    @Test func trattiSoloDellePersoneConAbbastanzaVoce() {
        let tratti = ConfrontoVoci.tratti(da: [
            battuta(.persona(1), 0, 39),
            battuta(.persona(2), 100, 141),
            battuta(.tu, 200, 300),
            battuta(.altri, 400, 500),
        ])
        #expect(tratti == [2: [tratto(100, 141)]])
    }

    @Test func trattiSenzaLeSovrapposizioni() {
        let tratti = ConfrontoVoci.tratti(da: [
            battuta(.persona(1), 0, 50),
            battuta(.persona(2), 10, 15),
            battuta(.tu, 18, 20),
        ])
        #expect(tratti == [1: [tratto(0, 10), tratto(15, 18), tratto(20, 50)]])
    }

    @Test func trattiSenzaGliSpezzoniSottoUnSecondo() {
        let tratti = ConfrontoVoci.tratti(da: [
            battuta(.persona(1), 0, 50),
            battuta(.altri, 0.5, 10),
        ])
        #expect(tratti == [1: [tratto(10, 50)]])
    }

    @Test func trattiDaMarkdownPerNumero() {
        let markdown = """
        # Riunione

        [00:00] **Persona 2:** ciao
        [00:45] — Segno —
        [00:50] **Tu:** sì
        """
        let tempi = [TempiBattuta(battuta(.persona(2), 0, 45)), TempiBattuta(battuta(.tu, 50, 60))]
        #expect(ConfrontoVoci.tratti(markdown: markdown, tempi: tempi, persone: [:]) == [2: [tratto(0, 45)]])
    }

    @Test func trattiDaMarkdownPerNome() {
        let markdown = "[00:00] **Sara:** ciao"
        let tempi = [TempiBattuta(battuta(.persona(2), 0, 45))]
        #expect(ConfrontoVoci.tratti(markdown: markdown, tempi: tempi, persone: ["2": "Sara"]) == [2: [tratto(0, 45)]])
    }

    @Test func trattiDaMarkdownConNomeDoppioNonSonoDiNessuno() {
        let markdown = "[00:00] **Sara:** ciao"
        let tempi = [TempiBattuta(battuta(.persona(2), 0, 45))]
        #expect(ConfrontoVoci.tratti(markdown: markdown, tempi: tempi, persone: ["2": "Sara", "3": "Sara"]) == [:])
    }

    @Test func trattiDalSoloMarkdownPerLeRiunioniVecchie() {
        // Three 20-second lines from Persona 2 with «Tu» in between: without battute.json the starts are enough.
        let md = ["[00:00] **Persona 2:** a", "[00:20] **Tu:** b", "[00:30] **Persona 2:** c", "[00:50] **Tu:** d",
                  "[01:00] **Persona 2:** e", "[01:20] **Tu:** f"].joined(separator: "\n")
        let tratti = ConfrontoVoci.tratti(markdown: md, persone: [:])
        #expect(tratti.keys.sorted() == [2])
        #expect(tratti[2]?.count == 3)
        // Edges are trimmed: half a second after the start, one second before the next line.
        #expect(tratti[2]?.first == TrattoVoce(inizio: 0.5, fine: 19))
    }

    @Test func estrattoELaBattutaPiuLungaDellaPersona() {
        let md = ["[00:05] **Persona 2:** corta", "[00:20] **Tu:** una battuta molto lunga ma non sua",
                  "[00:31] **Persona 2:** questa e' la piu' lunga", "[00:50] **Sara:** altra"].joined(separator: "\n")
        let estratto = ConfrontoVoci.estratto(markdown: md, numero: 2, persone: ["3": "Sara"])
        #expect(estratto?.testo == "questa e' la piu' lunga")
        #expect(estratto?.tempo == 31)
        // Ends at the next line, but no later than 15 seconds.
        #expect(estratto?.fine == 46)
        #expect(ConfrontoVoci.estratto(markdown: md, numero: 3, persone: ["3": "Sara"])?.testo == "altra")
        #expect(ConfrontoVoci.estratto(markdown: md, numero: 7, persone: [:]) == nil)
    }

    @Test func trattiDaMarkdownConConteggiDiversi() {
        let markdown = "[00:00] **Persona 1:** ciao\n[00:50] **Persona 2:** sì"
        let tempi = [TempiBattuta(battuta(.persona(1), 0, 45))]
        #expect(ConfrontoVoci.tratti(markdown: markdown, tempi: tempi, persone: [:]) == nil)
    }

    // MARK: notes and suggestions

    @Test func noteSoloDaAltreRiunioniStessoModelloENomiVeri() {
        let buona = riunione(["1": "Sara", "2": "Persona 3", "3": "  ", "4": "Person 4", "5": "Luca"])
        let esclusa = riunione(["1": "Marco"])
        let diversa = riunione(["1": "Anna"])
        let voci = VociRiunione(modello: "m1", impronte: ["1": [1, 0], "2": [0, 1], "3": [1, 1], "4": [1, 1], "5": []])
        let altroModello = VociRiunione(modello: "m0", impronte: ["1": [1, 0]])
        let note = ConfrontoVoci.note(
            da: [(buona, voci), (esclusa, voci), (diversa, altroModello)], esclusa: esclusa.id, modello: "m1")
        #expect(note == [VoceNota(nome: "Sara", impronta: [1, 0])])
    }

    @Test func propostaSopraSoglia() {
        let voci = VociRiunione(modello: "m1", impronte: ["1": [1, 0]])
        let proposte = ConfrontoVoci.proposte(
            riunione: riunione(), voci: voci,
            note: [VoceNota(nome: "Sara", impronta: [0, 1]), VoceNota(nome: "Sara", impronta: [1, 0])])
        #expect(proposte.map(\.numero) == [1])
        #expect(proposte.map(\.nome) == ["Sara"])
        #expect(abs((proposte.first?.somiglianza ?? 0) - 1) < 0.0001)
    }

    @Test func nessunaPropostaSottoSoglia() {
        let voci = VociRiunione(modello: "m1", impronte: ["1": [1, 0]])
        let note = [VoceNota(nome: "Sara", impronta: [0.5, 0.866])]
        #expect(ConfrontoVoci.proposte(riunione: riunione(), voci: voci, note: note).isEmpty)
    }

    @Test func nomeRifiutatoNonTorna() {
        let voci = VociRiunione(modello: "m1", impronte: ["1": [1, 0]], rifiutate: ["1": ["Sara"]])
        let note = [VoceNota(nome: "Sara", impronta: [1, 0])]
        #expect(ConfrontoVoci.proposte(riunione: riunione(), voci: voci, note: note).isEmpty)
    }

    @Test func nomeGiaPresenteNellaRiunioneNonSiPropone() {
        let voci = VociRiunione(modello: "m1", impronte: ["1": [1, 0]])
        let note = [VoceNota(nome: "Sara", impronta: [1, 0])]
        #expect(ConfrontoVoci.proposte(riunione: riunione(["2": "sara"]), voci: voci, note: note).isEmpty)
    }

    @Test func stessoNomeSoloAllaVocePiuSimile() {
        let voci = VociRiunione(modello: "m1", impronte: ["1": [0.8, 0.6], "2": [1, 0]])
        let note = [VoceNota(nome: "Sara", impronta: [1, 0])]
        let proposte = ConfrontoVoci.proposte(riunione: riunione(), voci: voci, note: note)
        #expect(proposte.map(\.numero) == [2])
    }

    @Test func chiHaGiaUnNomeNonRiceveProposte() {
        let voci = VociRiunione(modello: "m1", impronte: ["1": [1, 0], "2": [1, 0]])
        let note = [VoceNota(nome: "Sara", impronta: [1, 0])]
        let proposte = ConfrontoVoci.proposte(riunione: riunione(["1": "Luca", "2": "Persona 2"]), voci: voci, note: note)
        #expect(proposte.map(\.numero) == [2])
    }
}

import Foundation
import Testing
@testable import VoceCore

/// Manual only: STAYSAID_PROVA_VOCI=<.mlmodelc folder> and STAYSAID_PROVA_ARCHIVIO=<COPY of the meetings folder>.
/// Runs the real recovery on real meetings and prints only numbers: never text, never names.
@Suite("voci su riunioni vere")
struct VociVereTests {
    private struct NessunMotore: MotoreRiunioni {
        func parole(_ audio: URL) async throws -> [Parola] { [] }
        func turni(_ audio: URL) async throws -> [Turno] { [] }
    }
    private struct NessunSeparatore: SeparatoreVoce {
        func separa(microfono: URL, sistema: URL, uscita: URL) async throws {}
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STAYSAID_PROVA_ARCHIVIO"] != nil))
    @MainActor func ilRecuperoRiconosceLaStessaVoce() async throws {
        let ambiente = ProcessInfo.processInfo.environment
        let copia = URL(fileURLWithPath: ambiente["STAYSAID_PROVA_ARCHIVIO"]!, isDirectory: true)
        let calcolatore = ImpronteCoreML(modello: URL(fileURLWithPath: ambiente["STAYSAID_PROVA_VOCI"]!, isDirectory: true))
        let archivio = try ArchivioRiunioni(cartella: copia)
        let temporanea = FileManager.default.temporaryDirectory.appendingPathComponent("voci-vere-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporanea, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporanea) }
        let trascrizione = TrascrizioneRiunioni(
            archivio: archivio, motore: NessunMotore(), separatore: NessunSeparatore(), dizionario: { Dizionario(voci: []) },
            cartellaTesti: { temporanea }, comprimi: { _, _ in }, espandi: { try await AudioCompresso.espandi($0, in: $1) },
            cartellaTemporanea: temporanea)
        trascrizione.calcolatoreImpronte = { calcolatore }

        let inizio = Date()
        trascrizione.recuperaVoci()
        await trascrizione.attendiRecupero()
        print("VOCI recupero in \(Int(Date().timeIntervalSince(inizio))) s")

        let riunioni = await archivio.riunioni().filter { $0.trascrizione == .fatta }.sorted { $0.inizio < $1.inizio }
        var tutte: [(r: Int, id: UUID, n: String, v: [Float])] = []
        for (i, r) in riunioni.enumerated() {
            let voci = VociRiunione.leggi(in: await archivio.cartella(per: r.id))
            let conNome = (r.persone ?? [:]).count
            print("VOCI R\(i + 1): \(Int(r.durata / 60)) min, impronte per persone \(voci?.impronte.keys.sorted() ?? []), nomi gia' dati \(conNome), file \(voci == nil ? "assente" : "scritto")")
            for (n, v) in voci?.impronte ?? [:] { tutte.append((i + 1, r.id, n, v)) }
        }
        var coppie: [(Float, String)] = []
        for a in tutte.indices { for b in tutte.indices where b > a && tutte[a].r != tutte[b].r {
            coppie.append((ConfrontoVoci.somiglianza(tutte[a].v, tutte[b].v), "R\(tutte[a].r)-P\(tutte[a].n) / R\(tutte[b].r)-P\(tutte[b].n)"))
        } }
        coppie.sort { $0.0 > $1.0 }
        print("VOCI coppie tra riunioni diverse: \(coppie.count), sopra soglia \(coppie.filter { $0.0 >= ConfrontoVoci.soglia }.count)")
        for c in coppie.prefix(25) { print(String(format: "VOCI   %.2f  %@", c.0, c.1)) }
        if let ultimaSopra = coppie.last(where: { $0.0 >= ConfrontoVoci.soglia }), let primaSotto = coppie.first(where: { $0.0 < ConfrontoVoci.soglia }) {
            print(String(format: "VOCI stacco alla soglia: ultima sopra %.2f, prima sotto %.2f", ultimaSopra.0, primaSotto.0))
        }

        // Give a test name, only in the copy, to the person with the most similarities above threshold; then ask for suggestions elsewhere.
        guard let migliore = coppie.first, migliore.0 >= ConfrontoVoci.soglia else { print("VOCI nessuna coppia sopra soglia"); return }
        let quante = Dictionary(grouping: tutte.indices) { i in
            tutte.indices.filter { $0 != i && tutte[$0].r != tutte[i].r && ConfrontoVoci.somiglianza(tutte[$0].v, tutte[i].v) >= ConfrontoVoci.soglia }.count
        }
        let scelta = tutte[quante[quante.keys.max()!]!.first!]
        try await archivio.registraEsito(scelta.id, persone: [scelta.n: "Prova"], versione: 1)
        print("VOCI nome di prova a R\(scelta.r)-P\(scelta.n)")
        var proposte = 0
        for (i, r) in riunioni.enumerated() where r.id != scelta.id {
            let p = await trascrizione.proposteVoci(per: r.id)
            proposte += p.count
            print("VOCI R\(i + 1): proposte \(p.map { String(format: "P%d sembra %@ (%.2f)", $0.numero, $0.nome, $0.somiglianza) })")
        }
        print("VOCI proposte in tutto: \(proposte)")
        #expect(proposte > 0)
    }
}

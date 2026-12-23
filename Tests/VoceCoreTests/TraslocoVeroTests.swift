import Foundation
import Testing
@testable import VoceCore

/// Manual only: STAYSAID_PROVA_TRASLOCO=<folder holding a COPY of the old data folder, named Vocely>
/// and STAYSAID_PROVA_VECCHIA=<the real path the copy was taken from>. Prints numbers, never content.
@Suite("trasloco su dati veri")
struct TraslocoVeroTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STAYSAID_PROVA_TRASLOCO"] != nil))
    func laCopiaDeiDatiVeriSiSpostaSenzaPerdereNiente() throws {
        let fm = FileManager.default
        let ambiente = ProcessInfo.processInfo.environment
        let banco = URL(fileURLWithPath: ambiente["STAYSAID_PROVA_TRASLOCO"]!, isDirectory: true)
        let vera = ambiente["STAYSAID_PROVA_VECCHIA"]!
        let veraNuova = (vera as NSString).deletingLastPathComponent + "/Staysaid"
        let c = TraslocoStaysaid.Cartelle(vecchiDati: banco.appendingPathComponent("Vocely", isDirectory: true),
                                          nuoviDati: banco.appendingPathComponent("Staysaid", isDirectory: true),
                                          vecchiTesti: banco.appendingPathComponent("nessuna", isDirectory: true),
                                          nuoviTesti: banco.appendingPathComponent("nessuna-nuova", isDirectory: true))
        func conta(_ dir: URL) -> (file: Int, byte: Int) {
            var n = 0, b = 0
            for case let u as URL in fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) ?? .init() {
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if v?.isRegularFile == true { n += 1; b += v?.fileSize ?? 0 }
            }
            return (n, b)
        }
        let prima = conta(c.vecchiDati)
        let dettaturePrima = try JSONDecoder().decode([Dettatura].self, from: Data(contentsOf: c.vecchiDati.appendingPathComponent("dettature.json")))
        let riunioniPrima = TraslocoStaysaid.fileConPercorsi(in: c.vecchiDati).filter { $0.lastPathComponent == "riunione.json" }
            .compactMap { try? JSONDecoder().decode(Riunione.self, from: Data(contentsOf: $0)) }

        // The move, exactly as the app does it. The saved paths name the real folder, not the copy: fix those with the same code.
        let esito = try TraslocoStaysaid.esegui(c, testiScelti: "/altrove")
        #expect(esito.datiSpostati)
        try fm.removeItem(at: c.nuoviDati.appendingPathComponent(TraslocoStaysaid.segno))
        var riscritti = 0
        for file in TraslocoStaysaid.fileConPercorsi(in: c.nuoviDati) {
            let vecchio = try Data(contentsOf: file)
            #expect(TraslocoStaysaid.aggiusta(file, cambi: [(vera, veraNuova), ((vera as NSString).deletingLastPathComponent + "/Voce", veraNuova)], copie: c.nuoviDati.appendingPathComponent(TraslocoStaysaid.copie), radice: c.nuoviDati))
            if try Data(contentsOf: file) != vecchio { riscritti += 1 }
        }

        let dettature = try JSONDecoder().decode([Dettatura].self, from: Data(contentsOf: c.nuoviDati.appendingPathComponent("dettature.json")))
        #expect(dettature.count == dettaturePrima.count)
        var conAudio = 0, trovati = 0, ancoraVecchi = 0, altriCampiDiversi = 0
        for (nuova, vecchia) in zip(dettature, dettaturePrima) {
            if nuova.id != vecchia.id || nuova.testo != vecchia.testo || nuova.data != vecchia.data { altriCampiDiversi += 1 }
            guard let audio = nuova.audio else { continue }
            conAudio += 1
            if audio.hasPrefix(vera + "/") { ancoraVecchi += 1 }
            // In the copy the new folder is here, not in Application Support.
            if audio.hasPrefix(veraNuova + "/"), fm.fileExists(atPath: c.nuoviDati.path + audio.dropFirst(veraNuova.count)) { trovati += 1 }
        }
        let riunioni = TraslocoStaysaid.fileConPercorsi(in: c.nuoviDati).filter { $0.lastPathComponent == "riunione.json" }
            .compactMap { try? JSONDecoder().decode(Riunione.self, from: Data(contentsOf: $0)) }
        let dopo = conta(c.nuoviDati)
        let copie = conta(c.nuoviDati.appendingPathComponent(TraslocoStaysaid.copie))
        print("TRASLOCO file prima \(prima.file) (\(prima.byte / 1_000_000) MB), dopo senza le copie \(dopo.file - copie.file) (\((dopo.byte - copie.byte) / 1_000_000) MB), copie di sicurezza \(copie.file)")
        print("TRASLOCO file riscritti \(riscritti)")
        print("TRASLOCO dettature \(dettaturePrima.count) -> \(dettature.count), con audio \(conAudio), percorso nuovo e file presente \(trovati), rimaste sul percorso vecchio \(ancoraVecchi), altri campi cambiati \(altriCampiDiversi)")
        print("TRASLOCO riunioni \(riunioniPrima.count) -> \(riunioni.count), uguali a prima \(zip(riunioni, riunioniPrima).filter { $0 == $1 }.count)")
        #expect(dopo.file - copie.file == prima.file)
        #expect(ancoraVecchi == 0)
        #expect(altriCampiDiversi == 0)
        #expect(riunioni == riunioniPrima)
    }
}

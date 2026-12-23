import Foundation
import Testing
@testable import VoceCore

@Suite("trasloco a Staysaid")
struct TraslocoStaysaidTests {
    private let fm = FileManager.default

    private func banco() throws -> (radice: URL, c: TraslocoStaysaid.Cartelle) {
        let radice = fm.temporaryDirectory.appendingPathComponent("trasloco-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: radice, withIntermediateDirectories: true)
        let c = TraslocoStaysaid.Cartelle(vecchiDati: radice.appendingPathComponent("Supporto/Vocely", isDirectory: true),
                                          nuoviDati: radice.appendingPathComponent("Supporto/Staysaid", isDirectory: true),
                                          vecchiTesti: radice.appendingPathComponent("casa/Vocely", isDirectory: true),
                                          nuoviTesti: radice.appendingPathComponent("casa/Staysaid", isDirectory: true))
        return (radice, c)
    }

    /// Writes the files as the app does: JSON from Foundation, with escaped slashes.
    private func semina(_ c: TraslocoStaysaid.Cartelle, testi: URL) throws -> (audio: String, testo: String) {
        let riunione = c.vecchiDati.appendingPathComponent("riunioni/2026-12-01 10.00 A1B2C3D4", isDirectory: true)
        try fm.createDirectory(at: riunione, withIntermediateDirectories: true)
        try fm.createDirectory(at: c.vecchiDati.appendingPathComponent("audio", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: testi, withIntermediateDirectories: true)
        let audio = c.vecchiDati.appendingPathComponent("audio/uno.wav").path
        let testo = testi.appendingPathComponent("2026-12-01 Riunione.md").path
        try Data("wav".utf8).write(to: URL(fileURLWithPath: audio))
        try Data("# Riunione".utf8).write(to: URL(fileURLWithPath: testo))
        try JSONSerialization.data(withJSONObject: [["id": "x", "audio": audio, "testo": "Vocely/ resta nel testo"], ["id": "y", "testo": "senza audio"]])
            .write(to: c.vecchiDati.appendingPathComponent("dettature.json"))
        try JSONSerialization.data(withJSONObject: ["id": "r", "testo": testo, "nome": "Vocely"])
            .write(to: riunione.appendingPathComponent("riunione.json"))
        try JSONSerialization.data(withJSONObject: ["testo": testo, "modificato": 1.5])
            .write(to: riunione.appendingPathComponent("trascrizione.json"))
        try Data("[]".utf8).write(to: riunione.appendingPathComponent("battute.json"))
        return (audio, testo)
    }

    private func leggi(_ url: URL) throws -> Any { try JSONSerialization.jsonObject(with: Data(contentsOf: url)) }

    @Test func spostaIDatiEAggiustaIPercorsi() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        _ = try semina(c, testi: c.vecchiTesti)
        let esito = try TraslocoStaysaid.esegui(c, testiScelti: nil)
        #expect(esito == TraslocoStaysaid.Esito(datiSpostati: true, testiSpostati: true))
        #expect(!fm.fileExists(atPath: c.vecchiDati.path))
        #expect(!fm.fileExists(atPath: c.vecchiTesti.path))

        let dettature = try #require(try leggi(c.nuoviDati.appendingPathComponent("dettature.json")) as? [[String: Any]])
        let audio = try #require(dettature[0]["audio"] as? String)
        #expect(audio == c.nuoviDati.appendingPathComponent("audio/uno.wav").path)
        #expect(fm.fileExists(atPath: audio))
        // What the user said is never touched, even if it contains the old name.
        #expect(dettature[0]["testo"] as? String == "Vocely/ resta nel testo")

        let cartella = c.nuoviDati.appendingPathComponent("riunioni/2026-12-01 10.00 A1B2C3D4")
        let riunione = try #require(try leggi(cartella.appendingPathComponent("riunione.json")) as? [String: Any])
        let testo = try #require(riunione["testo"] as? String)
        #expect(testo == c.nuoviTesti.appendingPathComponent("2026-12-01 Riunione.md").path)
        #expect(fm.fileExists(atPath: testo))
        #expect(riunione["nome"] as? String == "Vocely")
        let registro = try #require(try leggi(cartella.appendingPathComponent("trascrizione.json")) as? [String: Any])
        #expect(registro["testo"] as? String == testo)
        #expect(registro["modificato"] as? Double == 1.5)
        #expect(fm.fileExists(atPath: c.nuoviDati.appendingPathComponent(TraslocoStaysaid.segno).path))
    }

    @Test func lasciaUnaCopiaDeiFileRiscritti() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        _ = try semina(c, testi: c.vecchiTesti)
        let prima = try Data(contentsOf: c.vecchiDati.appendingPathComponent("dettature.json"))
        try TraslocoStaysaid.esegui(c, testiScelti: nil)
        let copie = c.nuoviDati.appendingPathComponent(TraslocoStaysaid.copie)
        #expect(try Data(contentsOf: copie.appendingPathComponent("dettature.json")) == prima)
        #expect(fm.fileExists(atPath: copie.appendingPathComponent("riunioni/2026-12-01 10.00 A1B2C3D4/riunione.json").path))
        // Files without paths are neither rewritten nor copied.
        #expect(!fm.fileExists(atPath: copie.appendingPathComponent("riunioni/2026-12-01 10.00 A1B2C3D4/battute.json").path))
    }

    @Test func iTestiInUnaCartellaSceltaRestanoDoveSono() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        let scelta = radice.appendingPathComponent("casa/Riunioni", isDirectory: true)
        let (_, testo) = try semina(c, testi: scelta)
        // The default folder exists too, but the user is not using it.
        try fm.createDirectory(at: c.vecchiTesti, withIntermediateDirectories: true)
        let esito = try TraslocoStaysaid.esegui(c, testiScelti: scelta.path)
        #expect(esito == TraslocoStaysaid.Esito(datiSpostati: true, testiSpostati: false))
        #expect(fm.fileExists(atPath: c.vecchiTesti.path))
        let riunione = try #require(try leggi(c.nuoviDati.appendingPathComponent("riunioni/2026-12-01 10.00 A1B2C3D4/riunione.json")) as? [String: Any])
        #expect(riunione["testo"] as? String == testo)
    }

    @Test func nonToccaUnInstallazioneNuova() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        #expect(try TraslocoStaysaid.esegui(c, testiScelti: nil) == TraslocoStaysaid.Esito())
        #expect(!fm.fileExists(atPath: c.nuoviDati.path))
    }

    @Test func nonSovrascriveDatiNuoviGiaPresenti() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        _ = try semina(c, testi: c.vecchiTesti)
        try fm.createDirectory(at: c.nuoviDati, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: c.nuoviDati.appendingPathComponent("dettature.json"))
        let esito = try TraslocoStaysaid.esegui(c, testiScelti: nil)
        #expect(!esito.datiSpostati)
        // The old folder is left alone: nothing gets merged or deleted.
        #expect(fm.fileExists(atPath: c.vecchiDati.appendingPathComponent("dettature.json").path))
        #expect(try Data(contentsOf: c.nuoviDati.appendingPathComponent("dettature.json")) == Data("[]".utf8))
    }

    @Test func unAvvioInterrottoSiRiparaAlSuccessivo() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        _ = try semina(c, testi: c.vecchiTesti)
        // Moved, but the paths were never fixed: as if the app had been killed right after the rename.
        try fm.moveItem(at: c.vecchiDati, to: c.nuoviDati)
        try fm.moveItem(at: c.vecchiTesti, to: c.nuoviTesti)
        try TraslocoStaysaid.esegui(c, testiScelti: nil)
        let dettature = try #require(try leggi(c.nuoviDati.appendingPathComponent("dettature.json")) as? [[String: Any]])
        #expect(dettature[0]["audio"] as? String == c.nuoviDati.appendingPathComponent("audio/uno.wav").path)
    }

    @Test func laSecondaVoltaNonFaNiente() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        _ = try semina(c, testi: c.vecchiTesti)
        try TraslocoStaysaid.esegui(c, testiScelti: nil)
        let file = c.nuoviDati.appendingPathComponent("dettature.json")
        let prima = try Data(contentsOf: file)
        #expect(try TraslocoStaysaid.esegui(c, testiScelti: nil) == TraslocoStaysaid.Esito())
        #expect(try Data(contentsOf: file) == prima)
    }

    @Test func unaCartellaDalNomeSimileNonVieneScambiata() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        _ = try semina(c, testi: c.vecchiTesti)
        let simile = c.vecchiDati.path + "-vecchio/audio/x.wav"
        try JSONSerialization.data(withJSONObject: [["id": "x", "audio": simile]]).write(to: c.vecchiDati.appendingPathComponent("dettature.json"))
        try TraslocoStaysaid.esegui(c, testiScelti: nil)
        let dettature = try #require(try leggi(c.nuoviDati.appendingPathComponent("dettature.json")) as? [[String: Any]])
        #expect(dettature[0]["audio"] as? String == simile)
    }

    @Test func aggiustaAncheIPercorsiRimastiAlNomeDiDueVolteFa() throws {
        let (radice, c0) = try banco(); defer { try? fm.removeItem(at: radice) }
        let antica = radice.appendingPathComponent("Supporto/Voce", isDirectory: true)
        let c = TraslocoStaysaid.Cartelle(vecchiDati: c0.vecchiDati, nuoviDati: c0.nuoviDati, vecchiTesti: c0.vecchiTesti, nuoviTesti: c0.nuoviTesti, datiDiPrima: [antica])
        _ = try semina(c, testi: c.vecchiTesti)
        // The audio is in the data folder, the saved path still names the older one.
        try Data("wav".utf8).write(to: c.vecchiDati.appendingPathComponent("audio/due.wav"))
        try JSONSerialization.data(withJSONObject: [["id": "x", "audio": antica.appendingPathComponent("audio/due.wav").path]])
            .write(to: c.vecchiDati.appendingPathComponent("dettature.json"))
        try TraslocoStaysaid.esegui(c, testiScelti: nil)
        let dettature = try #require(try leggi(c.nuoviDati.appendingPathComponent("dettature.json")) as? [[String: Any]])
        let audio = try #require(dettature[0]["audio"] as? String)
        #expect(audio == c.nuoviDati.appendingPathComponent("audio/due.wav").path)
        #expect(fm.fileExists(atPath: audio))
    }

    @Test func tieneLaDataDiModifica() throws {
        let (radice, c) = try banco(); defer { try? fm.removeItem(at: radice) }
        _ = try semina(c, testi: c.vecchiTesti)
        let vecchia = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: vecchia], ofItemAtPath: c.vecchiDati.appendingPathComponent("dettature.json").path)
        try TraslocoStaysaid.esegui(c, testiScelti: nil)
        let data = try fm.attributesOfItem(atPath: c.nuoviDati.appendingPathComponent("dettature.json").path)[.modificationDate] as? Date
        #expect(data == vecchia)
    }
}

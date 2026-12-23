import Foundation
import Testing
@testable import VoceCore

@Suite struct SpezzoneRiunioneTests {
    private let cartella = FileManager.default.temporaryDirectory.appendingPathComponent("spezzone-\(UUID().uuidString)", isDirectory: true)

    /// Ten seconds of silence with a short click at `istante`.
    private func riunione(colpoA istante: Double) throws -> URL {
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        var campioni = [Int16](repeating: 0, count: 160_000)
        let inizio = Int(istante * 16_000)
        for i in 0..<160 { campioni[inizio + i] = 20_000 }
        var dati = ScrittoreWAV.intestazione(byteDati: UInt32(campioni.count * 2))
        campioni.withUnsafeBufferPointer { dati.append(Data(buffer: $0)) }
        let url = cartella.appendingPathComponent("sistema.wav")
        try dati.write(to: url)
        return url
    }

    @Test func tagliaNelPuntoGiustoConIlMargine() throws {
        defer { try? FileManager.default.removeItem(at: cartella) }
        let wav = try riunione(colpoA: 5)
        let uscita = cartella.appendingPathComponent("taglio.wav")
        try SpezzoneRiunione.taglia(wav, inizio: 4.8, fine: 5.5, in: uscita)
        let taglio = try LettoreWAV(uscita)
        // 0.7 seconds of line plus 0.3 before and 0.3 after.
        #expect(taglio.campioni == 20_800)
        let campioni = try taglio.leggi(da: 0, quanti: taglio.campioni)
        // The click was at 5.0: in the cut, which starts at 4.5, it sits at half a second.
        #expect(campioni.firstIndex { $0 > 0.5 } == 8_000)
    }

    @Test func aiBordiSiFermaAlFile() throws {
        defer { try? FileManager.default.removeItem(at: cartella) }
        let wav = try riunione(colpoA: 5)
        let uscita = cartella.appendingPathComponent("taglio.wav")
        try SpezzoneRiunione.taglia(wav, inizio: 0, fine: 60, in: uscita)
        #expect(try LettoreWAV(uscita).campioni == 160_000)
        #expect(throws: (any Error).self) { try SpezzoneRiunione.taglia(wav, inizio: 30, fine: 31, in: uscita) }
    }

    @Test func scriveUnM4aDaWavEDaM4aESovrascrive() async throws {
        defer { try? FileManager.default.removeItem(at: cartella) }
        let wav = try riunione(colpoA: 5)
        let uscita = cartella.appendingPathComponent("citazione.m4a")
        try await SpezzoneRiunione.scrivi(da: wav, inizio: 4, fine: 6, in: uscita)
        let primo = try #require(try FileManager.default.attributesOfItem(atPath: uscita.path)[.size] as? Int)
        #expect(primo > 0)

        // The meeting is compressed by now: the clip is cut all the same, and the earlier file is replaced.
        let compressa = cartella.appendingPathComponent("sistema.m4a")
        try await AudioCompresso.comprimi(wav, in: compressa)
        try await SpezzoneRiunione.scrivi(da: compressa, inizio: 4, fine: 6, in: uscita)
        let riaperto = cartella.appendingPathComponent("riaperto.wav")
        try await AudioCompresso.espandi(uscita, in: riaperto)
        #expect(abs(try LettoreWAV(riaperto).durata - 2.6) < 0.15)
        // The source stays where it is.
        #expect(FileManager.default.fileExists(atPath: compressa.path))
    }
}

import Foundation
import Testing
@testable import VoceCore

private func fileTemporaneo() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("voce-test-\(UUID().uuidString).wav")
}

private func uint32(_ d: Data, _ o: Int) -> UInt32 {
    UInt32(littleEndian: d.subdata(in: o..<o + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
}

private func uint16(_ d: Data, _ o: Int) -> UInt16 {
    UInt16(littleEndian: d.subdata(in: o..<o + 2).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) })
}

private func testo(_ d: Data, _ o: Int) -> String {
    String(decoding: d.subdata(in: o..<o + 4), as: UTF8.self)
}

private func silenzio(_ secondi: Double) -> [Int16] { Array(repeating: 0, count: Int((secondi * 16_000).rounded())) }

/// 440 Hz sine wave at half of full scale amplitude: about -9 dBFS.
private func voce(_ secondi: Double) -> [Int16] {
    (0..<Int((secondi * 16_000).rounded())).map { Int16(16_384 * sin(2 * Double.pi * 440 * Double($0) / 16_000)) }
}

/// Feeds the samples to the detector in chunks of 1000, not aligned to the windows; counts the triggers.
private func alimenta(_ r: inout RilevatoreSilenzio, _ campioni: [Int16]) -> (scatti: Int, livelli: [Float]) {
    var scatti = 0
    var livelli: [Float] = []
    var i = 0
    while i < campioni.count {
        let fine = min(i + 1_000, campioni.count)
        let esito = r.aggiungi(campioni[i..<fine])
        if esito.silenzio { scatti += 1 }
        livelli += esito.livelli
        i = fine
    }
    return (scatti, livelli)
}

@Suite struct ScrittoreWAVTests {
    @Test func intestazioneCorrettaDopoLaChiusura() throws {
        let url = fileTemporaneo()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try ScrittoreWAV(url: url)
        try w.scrivi(voce(0.1))
        try w.chiudi()

        let d = try Data(contentsOf: url)
        #expect(d.count == 44 + 3_200)
        #expect(testo(d, 0) == "RIFF")
        #expect(uint32(d, 4) == 36 + 3_200)
        #expect(testo(d, 8) == "WAVE")
        #expect(testo(d, 12) == "fmt ")
        #expect(uint32(d, 16) == 16)
        #expect(uint16(d, 20) == 1)
        #expect(uint16(d, 22) == 1)
        #expect(uint32(d, 24) == 16_000)
        #expect(uint32(d, 28) == 32_000)
        #expect(uint16(d, 32) == 2)
        #expect(uint16(d, 34) == 16)
        #expect(testo(d, 36) == "data")
        #expect(uint32(d, 40) == 3_200)
    }

    @Test func intestazioneScrittaSubitoConDatiAZero() throws {
        let url = fileTemporaneo()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try ScrittoreWAV(url: url)
        let d = try Data(contentsOf: url)
        #expect(d.count == 44)
        #expect(uint32(d, 4) == 36)
        #expect(uint32(d, 40) == 0)
        try w.chiudi()
    }

    @Test func datiNelFilePrimaDellaChiusura() throws {
        let url = fileTemporaneo()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try ScrittoreWAV(url: url)
        let campioni: [Int16] = [1, -2, 300, -32_768, 32_767]
        try w.scrivi(campioni)

        let d = try Data(contentsOf: url)
        #expect(d.count == 44 + campioni.count * 2)
        #expect(uint32(d, 40) == 0)
        let letti = (0..<campioni.count).map { Int16(bitPattern: uint16(d, 44 + $0 * 2)) }
        #expect(letti == campioni)
        try w.chiudi()
    }

    @Test func durataDaiCampioniScritti() throws {
        let url = fileTemporaneo()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try ScrittoreWAV(url: url)
        try w.scrivi(silenzio(1))
        try w.scrivi(voce(0.5))
        #expect(w.campioniScritti == 24_000)
        #expect(w.durata == 1.5)
        try w.chiudi()
        try w.chiudi()
        #expect(w.durata == 1.5)
        #expect(try Data(contentsOf: url).count == 44 + 48_000)
    }
}

@Suite struct RilevatoreSilenzioTests {
    @Test func scattaUnaVoltaSola() {
        var r = RilevatoreSilenzio(silenzioMassimo: 1)
        let primo = alimenta(&r, silenzio(1))
        #expect(primo.scatti == 1)
        let dopo = alimenta(&r, silenzio(3) + voce(0.5) + silenzio(2))
        #expect(dopo.scatti == 0)
    }

    @Test func nonScattaSottoLaSogliaDiTempo() {
        var r = RilevatoreSilenzio(silenzioMassimo: 1)
        #expect(alimenta(&r, silenzio(0.9)).scatti == 0)
        #expect(!r.scattato)
    }

    @Test func laVoceAzzeraIlConto() {
        var r = RilevatoreSilenzio(silenzioMassimo: 1)
        #expect(alimenta(&r, silenzio(0.9) + voce(0.1) + silenzio(0.9)).scatti == 0)
        #expect(alimenta(&r, silenzio(0.1)).scatti == 1)
    }

    @Test func sogliaNonMultiplaEsatta() {
        var r = RilevatoreSilenzio(silenzioMassimo: 0.3)
        #expect(r.finestreMassime == 3)
        #expect(alimenta(&r, silenzio(0.3)).scatti == 1)
    }

    @Test func livelliVentiAlSecondoTraZeroEUno() {
        var r = RilevatoreSilenzio(silenzioMassimo: 60)
        let muto = alimenta(&r, silenzio(1)).livelli
        #expect(muto.count == 20)
        #expect(muto.allSatisfy { $0 == 0 })
        let forte = alimenta(&r, voce(1)).livelli
        #expect(forte.count == 20)
        #expect(forte.allSatisfy { $0 == 1 })
    }

    @Test func livelloSullaScala() {
        #expect(RilevatoreSilenzio.livello(-60) == 0)
        #expect(RilevatoreSilenzio.livello(-35) == 0.5)
        #expect(RilevatoreSilenzio.livello(-10) == 1)
        #expect(RilevatoreSilenzio.livello(-.infinity) == 0)
    }
}

@Suite struct RegistratoreMicrofonoTests {
    @Test func fermaSenzaAvvioLanciaNonInCorso() async {
        let r = RegistratoreMicrofono()
        await #expect(throws: ErroreRegistratore.nonInCorso) { try await r.ferma() }
    }
}

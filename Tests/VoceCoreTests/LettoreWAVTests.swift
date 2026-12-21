import Foundation
import Testing
@testable import VoceCore

struct LettoreWAVTests {
    let cartella: URL

    init() throws {
        cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voce-wav-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
    }

    // MARK: - Aiuti

    static func u32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    static func u16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    /// WAV a mano: `dimensioneInTesta` è la lunghezza dichiarata del blocco `data`, `prima` blocchi in più prima di `data`.
    func scrivi(_ campioni: [Int16], dimensioneInTesta: UInt32? = nil, prima: [Data] = [], canali: UInt16 = 1, bit: UInt16 = 16) throws -> URL {
        var d = Data("RIFF".utf8)
        d.append(Self.u32(0))
        d.append(Data("WAVE".utf8))
        d.append(Data("fmt ".utf8))
        d.append(Self.u32(16))
        d.append(Self.u16(1)); d.append(Self.u16(canali))
        d.append(Self.u32(16000)); d.append(Self.u32(32000))
        d.append(Self.u16(2)); d.append(Self.u16(bit))
        for blocco in prima { d.append(blocco) }
        d.append(Data("data".utf8))
        d.append(Self.u32(dimensioneInTesta ?? UInt32(campioni.count * 2)))
        for c in campioni { d.append(Self.u16(UInt16(bitPattern: c))) }
        let url = cartella.appendingPathComponent("\(UUID().uuidString).wav")
        try d.write(to: url)
        return url
    }

    /// Blocco `LIST` con la sua misura (pari).
    static func blocco(_ nome: String, byte: Int) -> Data {
        var d = Data(nome.utf8)
        d.append(u32(UInt32(byte)))
        d.append(Data(count: byte))
        return d
    }

    // MARK: - Casi

    @Test func lunghezzaInTestaAZeroValeQuellaDelFile() throws {
        let url = try scrivi([0, 16384, -16384, 8192], dimensioneInTesta: 0)
        let l = try LettoreWAV(url)
        #expect(l.campioni == 4)
        #expect(try l.leggiTutto() == [0, 0.5, -0.5, 0.25])
    }

    @Test func bloccoInPiuPrimaDiData() throws {
        let url = try scrivi([16384, 16384, 16384], prima: [Self.blocco("LIST", byte: 26), Self.blocco("junk", byte: 7 + 1)])
        let l = try LettoreWAV(url)
        #expect(l.campioni == 3)
        #expect(try l.leggiTutto() == [0.5, 0.5, 0.5])
    }

    @Test func bloccoDispariHaIlByteDiRiempimento() throws {
        // Misura dichiarata 5: dopo i 5 byte c'è un byte di riempimento.
        var dispari = Data("odd ".utf8)
        dispari.append(Self.u32(5))
        dispari.append(Data(count: 6))
        let l = try LettoreWAV(try scrivi([16384, -16384], prima: [dispari]))
        #expect(try l.leggiTutto() == [0.5, -0.5])
    }

    @Test func letturaATrattiUgualeAQuellaIntera() throws {
        let campioni = (0..<1000).map { Int16(($0 * 37) % 20000 - 10000) }
        let l = try LettoreWAV(try scrivi(campioni, dimensioneInTesta: 0))
        let intera = try l.leggiTutto()
        #expect(intera.count == 1000)
        var a_tratti: [Float] = []
        var da = 0
        while da < l.campioni {
            let pezzo = try l.leggi(da: da, quanti: 333)
            a_tratti += pezzo
            da += pezzo.count
        }
        #expect(a_tratti == intera)
        #expect(intera[10] == Float(campioni[10]) / 32768)
    }

    @Test func lettureOltreLaFineSiTroncano() throws {
        let l = try LettoreWAV(try scrivi([1, 2, 3, 4]))
        #expect(try l.leggi(da: 2, quanti: 100).count == 2)
        #expect(try l.leggi(da: 4, quanti: 10).isEmpty)
        #expect(try l.leggi(da: 99, quanti: 10).isEmpty)
        #expect(try l.leggi(da: -5, quanti: 2).count == 2)
    }

    @Test func byteFinaleSpaiatoSiIgnora() throws {
        let url = try scrivi([100, 200])
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data([7]))
        try h.close()
        #expect(try LettoreWAV(url).campioni == 2)
    }

    @Test func senzaDatiOFormatoSbagliatoIllegibile() throws {
        let vuoto = cartella.appendingPathComponent("vuoto.wav")
        try Data().write(to: vuoto)
        #expect(throws: ErroreAudio.illeggibile) { try LettoreWAV(vuoto) }

        let stereo = try scrivi([1, 2], canali: 2)
        #expect(throws: ErroreAudio.illeggibile) { try LettoreWAV(stereo) }

        let a8bit = try scrivi([1, 2], bit: 8)
        #expect(throws: ErroreAudio.illeggibile) { try LettoreWAV(a8bit) }

        var senzaData = try Data(contentsOf: try scrivi([]))
        senzaData.removeLast(8)
        let url = cartella.appendingPathComponent("senza-data.wav")
        try senzaData.write(to: url)
        #expect(throws: ErroreAudio.illeggibile) { try LettoreWAV(url) }
    }

    @Test func durataDalNumeroDiCampioni() throws {
        let l = try LettoreWAV(try scrivi([Int16](repeating: 1, count: 32000)))
        #expect(l.durata == 2)
    }

    // MARK: - Taglio

    @Test func tagliaNelSilenzio() {
        // Trenta secondi di rumore con una pausa di 0,5 s tra 12,0 e 12,5 s.
        var coda = (0..<480_000).map { Float(($0 % 7) + 1) * 0.1 }
        let da = 12 * 16000, a = da + 8000
        for i in da..<a { coda[i] = 0 }
        let punto = TaglioBlocchi.punto(in: coda)
        #expect(punto >= da && punto < a)
    }

    @Test func tagliaNellaPausaPiuQuieta() {
        // Due pause: una con un fruscio, una di zeri. Vince quella di zeri.
        var coda = [Float](repeating: 0.5, count: 160_000)
        for i in 20_000..<30_000 { coda[i] = 0.01 }
        for i in 100_000..<110_000 { coda[i] = 0 }
        let punto = TaglioBlocchi.punto(in: coda)
        #expect(punto >= 100_000 && punto < 110_000)
    }

    @Test func codaCortaTagliaAMeta() {
        #expect(TaglioBlocchi.punto(in: [Float](repeating: 1, count: 1000)) == 500)
        #expect(TaglioBlocchi.punto(in: []) == 0)
    }
}

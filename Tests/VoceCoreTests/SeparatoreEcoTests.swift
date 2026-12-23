import Foundation
import Testing
@testable import VoceCore

@Suite struct SeparatoreEcoTests {
    private static let fs = 16_000

    @Test func soloEcoDegliAltriEQuasiTuttoZero() async throws {
        let cartella = try CartellaEco()
        let n = 45 * Self.fs
        let altri = voceSinteticaEco(secondi: 45, seme: 1, ampiezza: 0.1)
        let eco = ecoSinteticaEco(altri.campioni, lunghezza: n, guadagno: 0.4) { _ in 700 }
        let mic = sommaEco(eco, rumoreEco(n, seme: 2, livello: 1e-3))
        let uscita = try await cartella.separa(microfono: mic, sistema: altri.campioni)

        #expect(uscita.count == n)
        let zeri = frazioneZeriEco(uscita, 0..<n)
        let rapporto = energiaEco(uscita, 0..<n) / energiaEco(mic, 0..<n)
        #expect(zeri > 0.9)
        #expect(rapporto < 0.01)
        let rimasti = try cartella.fileNascosti()
        #expect(rimasti.isEmpty)
    }

    /// Muted at times: the zeros must not let the echo through while the microphone is on.
    @Test func mutoATrattiNonLasciaPassareLEco() async throws {
        let cartella = try CartellaEco()
        let n = 60 * Self.fs
        let altri = voceSinteticaEco(secondi: 60, seme: 21, ampiezza: 0.1)
        let eco = ecoSinteticaEco(altri.campioni, lunghezza: n, guadagno: 0.4) { _ in 700 }
        var mic = sommaEco(eco, rumoreEco(n, seme: 22, livello: 1e-3))
        for i in 0..<n where (i / Self.fs) % 10 < 7 { mic[i] = 0 }
        let uscita = try await cartella.separa(microfono: mic, sistema: altri.campioni)

        #expect(uscita.count == n)
        #expect(frazioneZeriEco(uscita, 0..<n) > 0.9)
        #expect(energiaEco(uscita, 0..<n) / energiaEco(mic, 0..<n) < 0.02)
    }

    @Test func chiRegistraDaSoloVieneTenuto() async throws {
        let cartella = try CartellaEco()
        let n = 40 * Self.fs
        let mia = voceSinteticaEco(secondi: 40, seme: 3, ampiezza: 0.1)
        let mic = sommaEco(mia.campioni, rumoreEco(n, seme: 4, livello: 1e-3))
        // Speakers muted: the system track exists but it's silence.
        let uscita = try await cartella.separa(microfono: mic, sistema: [Float](repeating: 0, count: n))

        #expect(uscita.count == n)
        let tenuta = tenutaEco(uscita: uscita, voce: mia.campioni, tratti: mia.tratti)
        #expect(tenuta.energia > 0.9)
        #expect(tenuta.errore < 0.05)
    }

    @Test func parlaSopraGliAltriVieneTenutoSenzaEco() async throws {
        let cartella = try CartellaEco()
        let n = 50 * Self.fs
        let altri = voceSinteticaEco(secondi: 50, seme: 5, ampiezza: 0.1)
        let mia = voceSinteticaEco(secondi: 50, seme: 6, ampiezza: 0.15)
        let eco = ecoSinteticaEco(altri.campioni, lunghezza: n, guadagno: 0.4) { _ in 700 }
        let mic = sommaEco(sommaEco(mia.campioni, eco), rumoreEco(n, seme: 7, livello: 1e-3))
        let uscita = try await cartella.separa(microfono: mic, sistema: altri.campioni)

        #expect(uscita.count == n)
        let tenuta = tenutaEco(uscita: uscita, voce: mia.campioni, tratti: mia.tratti)
        #expect(tenuta.energia > 0.8)
        // Keeping the microphone as is, echo included, the error would be about 0.06.
        #expect(tenuta.errore < 0.02)
    }

    @Test func senzaTracciaDiSistemaLaVoceResta() async throws {
        let cartella = try CartellaEco()
        let n = 30 * Self.fs
        let mia = voceSinteticaEco(secondi: 30, seme: 8, ampiezza: 0.1)
        let mic = sommaEco(mia.campioni, rumoreEco(n, seme: 9, livello: 1e-3))

        let mancante = try await cartella.separa(microfono: mic, sistema: nil)
        #expect(mancante.count == n)
        let tenutaMancante = tenutaEco(uscita: mancante, voce: mia.campioni, tratti: mia.tratti)
        #expect(tenutaMancante.energia > 0.9)
        #expect(tenutaMancante.errore < 0.05)

        let vuota = try await cartella.separa(microfono: mic, sistema: [])
        #expect(vuota.count == n)
        let tenutaVuota = tenutaEco(uscita: vuota, voce: mia.campioni, tratti: mia.tratti)
        #expect(tenutaVuota.energia > 0.9)
        #expect(tenutaVuota.errore < 0.05)
    }

    @Test func saltoDiRitardoAMetaTieneFuoriLEco() async throws {
        let cartella = try CartellaEco()
        let n = 60 * Self.fs
        let salto = 30 * Self.fs + Self.fs / 2
        let altri = voceSinteticaEco(secondi: 60, seme: 10, ampiezza: 0.1)
        let eco = ecoSinteticaEco(altri.campioni, lunghezza: n, guadagno: 0.4) { $0 < salto ? 800 : 800 + Self.fs / 10 }
        let mic = sommaEco(eco, rumoreEco(n, seme: 11, livello: 1e-3))
        let uscita = try await cartella.separa(microfono: mic, sistema: altri.campioni)

        #expect(uscita.count == n)
        // Outside three seconds on each side of the jump.
        let prima = 0..<(salto - 3 * Self.fs), dopo = (salto + 3 * Self.fs)..<n
        let zeri = (frazioneZeriEco(uscita, prima) * Double(prima.count) + frazioneZeriEco(uscita, dopo) * Double(dopo.count))
            / Double(prima.count + dopo.count)
        let rapporto = (energiaEco(uscita, prima) + energiaEco(uscita, dopo)) / (energiaEco(mic, prima) + energiaEco(mic, dopo))
        #expect(zeri > 0.9)
        #expect(rapporto < 0.01)
    }

    @Test(arguments: [1, 300, 511, 16_000 * 30 + 123])
    func lunghezzaUgualeAlMicrofono(campioni: Int) async throws {
        let cartella = try CartellaEco()
        let mic = rumoreEco(campioni, seme: 12, livello: 0.05)
        // System shorter than the microphone: where it's missing it counts as zero.
        let sistema = rumoreEco(campioni / 2, seme: 13, livello: 0.05)
        let uscita = try await cartella.separa(microfono: mic, sistema: sistema)
        #expect(uscita.count == campioni)
    }

    @Test func microfonoDiSoliZeriDaZeri() async throws {
        let cartella = try CartellaEco()
        let n = 30 * Self.fs
        let altri = voceSinteticaEco(secondi: 30, seme: 14, ampiezza: 0.1)
        let uscita = try await cartella.separa(microfono: [Float](repeating: 0, count: n), sistema: altri.campioni)
        #expect(uscita.count == n)
        let diversi = uscita.filter { $0 != 0 }.count
        #expect(diversi == 0)
    }

    @Test func microfonoVuotoDaUscitaVuotaValida() async throws {
        let cartella = try CartellaEco()
        let altri = voceSinteticaEco(secondi: 10, seme: 15, ampiezza: 0.1)
        let uscita = try await cartella.separa(microfono: [], sistema: altri.campioni)
        #expect(uscita.isEmpty)
    }

    @Test func microfonoMancanteEIlleggibile() async throws {
        let cartella = try CartellaEco()
        let mancante = cartella.url.appendingPathComponent("nessuno.wav")
        await #expect(throws: ErroreAudio.illeggibile) {
            try await SeparatoreEco().separa(microfono: mancante, sistema: mancante, uscita: cartella.url.appendingPathComponent("u.wav"))
        }
        let uscitaScritta = FileManager.default.fileExists(atPath: cartella.url.appendingPathComponent("u.wav").path)
        #expect(!uscitaScritta)
    }
}

// MARK: - Test folder

private final class CartellaEco {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("SeparatoreEcoTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// `sistema` nil: missing file. Returns the output read from the WAV, checking its header.
    func separa(microfono: [Float], sistema: [Float]?) async throws -> [Float] {
        let id = UUID().uuidString
        let mic = url.appendingPathComponent("\(id).mic.wav")
        let sis = url.appendingPathComponent("\(id).system.wav")
        let uscita = url.appendingPathComponent("\(id).voce.wav")
        try scriviWAVEco(microfono, in: mic)
        if let sistema { try scriviWAVEco(sistema, in: sis) }
        try await SeparatoreEco().separa(microfono: mic, sistema: sis, uscita: uscita)
        return try leggiWAVEco(uscita)
    }

    func fileNascosti() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0.hasPrefix(".") }
    }
}

private struct ErroreWAVEco: Error {}

private func scriviWAVEco(_ campioni: [Float], in url: URL) throws {
    var byte: [UInt8] = []
    byte.reserveCapacity(44 + 2 * campioni.count)
    func le32(_ v: UInt32) { for i in 0..<4 { byte.append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
    func le16(_ v: UInt16) { byte.append(UInt8(v & 0xFF)); byte.append(UInt8(v >> 8)) }
    let dati = UInt32(2 * campioni.count)
    byte.append(contentsOf: Array("RIFF".utf8)); le32(dati + 36)
    byte.append(contentsOf: Array("WAVE".utf8))
    byte.append(contentsOf: Array("fmt ".utf8)); le32(16)
    le16(1); le16(1); le32(16_000); le32(32_000); le16(2); le16(16)
    byte.append(contentsOf: Array("data".utf8)); le32(dati)
    for c in campioni {
        let v = Int16(max(-32768, min(32767, (c * 32768).rounded())))
        le16(UInt16(bitPattern: v))
    }
    try Data(byte).write(to: url)
}

private func leggiWAVEco(_ url: URL) throws -> [Float] {
    let byte = [UInt8](try Data(contentsOf: url))
    guard byte.count >= 44,
          byte[0..<4].elementsEqual("RIFF".utf8), byte[8..<12].elementsEqual("WAVE".utf8),
          byte[36..<40].elementsEqual("data".utf8) else { throw ErroreWAVEco() }
    let dati = Int(UInt32(byte[40]) | UInt32(byte[41]) << 8 | UInt32(byte[42]) << 16 | UInt32(byte[43]) << 24)
    guard dati == byte.count - 44 else { throw ErroreWAVEco() }
    return stride(from: 44, to: byte.count - 1, by: 2).map {
        Float(Int16(bitPattern: UInt16(byte[$0]) | UInt16(byte[$0 + 1]) << 8)) / 32768
    }
}

// MARK: - Signals

private struct CasualeEco {
    var stato: UInt64

    mutating func prossimo() -> UInt64 {
        stato &+= 0x9E37_79B9_7F4A_7C15
        var z = stato
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// In [0, 1).
    mutating func uniforme() -> Float { Float(prossimo() >> 40) / Float(1 << 24) }

    mutating func gauss() -> Float {
        let u1 = max(uniforme(), 1e-7), u2 = uniforme()
        return (-2 * log(u1)).squareRoot() * cos(2 * Float.pi * u2)
    }
}

private struct VoceSinteticaEco {
    var campioni: [Float]
    /// Stretches where it speaks, in samples.
    var tratti: [Range<Int>]
}

/// Voice-band noise modulated in syllables, in 1.5-3.5 s stretches with 1-2.5 s pauses.
/// `ampiezza` is the RMS value within the stretches, modulation aside.
private func voceSinteticaEco(secondi: Double, seme: UInt64, ampiezza: Float) -> VoceSinteticaEco {
    var casuale = CasualeEco(stato: seme)
    let fs = 16_000
    let n = Int(secondi * Double(fs))
    var portante = [Float](repeating: 0, count: n)
    var precedente: Float = 0, basso1: Float = 0, basso2: Float = 0
    var quadrati = 0.0
    for i in 0..<n {
        let w = casuale.gauss()
        let alto = w - 0.95 * precedente
        precedente = w
        basso1 += 0.5 * (alto - basso1)
        basso2 += 0.5 * (basso1 - basso2)
        portante[i] = basso2
        quadrati += Double(basso2 * basso2)
    }
    let scala = ampiezza / Float((quadrati / Double(max(n, 1))).squareRoot())

    var tratti: [Range<Int>] = []
    var t = Int((0.3 + 0.7 * casuale.uniforme()) * Float(fs))
    while t < n {
        let fine = min(n, t + Int((1.5 + 2 * casuale.uniforme()) * Float(fs)))
        tratti.append(t..<fine)
        t = fine + Int((1 + 1.5 * casuale.uniforme()) * Float(fs))
    }
    var campioni = [Float](repeating: 0, count: n)
    for tratto in tratti {
        let fase = casuale.uniforme() * 2 * Float.pi
        for i in tratto {
            let sillabe = 0.6 + 0.4 * sin(2 * Float.pi * 4 * Float(i) / Float(fs) + fase)
            let bordo = min(1, Float(min(i - tratto.lowerBound, tratto.upperBound - 1 - i)) / 160)
            campioni[i] = portante[i] * scala * sillabe * bordo
        }
    }
    return VoceSinteticaEco(campioni: campioni, tratti: tratti)
}

/// Echo from the speakers: three reflections, with a delay that can change over time.
private func ecoSinteticaEco(_ s: [Float], lunghezza n: Int, guadagno: Float, ritardo: (Int) -> Int) -> [Float] {
    func campione(_ i: Int) -> Float { i >= 0 && i < s.count ? s[i] : 0 }
    return (0..<n).map { t in
        let d = ritardo(t)
        return guadagno * (campione(t - d) + 0.5 * campione(t - d - 40) + 0.25 * campione(t - d - 120))
    }
}

private func rumoreEco(_ n: Int, seme: UInt64, livello: Float) -> [Float] {
    var casuale = CasualeEco(stato: seme)
    var uscita = [Float](repeating: 0, count: n)
    for i in 0..<n { uscita[i] = casuale.gauss() * livello }
    return uscita
}

private func sommaEco(_ a: [Float], _ b: [Float]) -> [Float] {
    var uscita = [Float](repeating: 0, count: max(a.count, b.count))
    for i in a.indices { uscita[i] += a[i] }
    for i in b.indices { uscita[i] += b[i] }
    return uscita
}

private func energiaEco(_ v: [Float], _ intervallo: Range<Int>) -> Double {
    var somma = 0.0
    for i in intervallo.clamped(to: 0..<v.count) { somma += Double(v[i] * v[i]) }
    return somma
}

private func frazioneZeriEco(_ v: [Float], _ intervallo: Range<Int>) -> Double {
    let r = intervallo.clamped(to: 0..<v.count)
    guard !r.isEmpty else { return 1 }
    return Double(r.filter { v[$0] == 0 }.count) / Double(r.count)
}

/// In the stretches where it speaks, shortened by 0.1 s per side: how much of the voice energy remains in the output
/// and how much the output deviates from it, both relative to the voice energy.
private func tenutaEco(uscita: [Float], voce: [Float], tratti: [Range<Int>]) -> (energia: Double, errore: Double) {
    var voceTot = 0.0, uscitaTot = 0.0, erroreTot = 0.0
    for tratto in tratti {
        let r = (tratto.lowerBound + 1_600)..<max(tratto.lowerBound + 1_600, tratto.upperBound - 1_600)
        for i in r where i < uscita.count && i < voce.count {
            voceTot += Double(voce[i] * voce[i])
            uscitaTot += Double(uscita[i] * uscita[i])
            let d = uscita[i] - voce[i]
            erroreTot += Double(d * d)
        }
    }
    guard voceTot > 0 else { return (0, 1) }
    return (uscitaTot / voceTot, erroreTot / voceTot)
}

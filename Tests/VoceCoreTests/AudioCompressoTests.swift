import Foundation
import Testing
@testable import VoceCore

/// Cartella temporanea per un test.
private struct Banco {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID().uuidString)", isDirectory: true)

    init() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func pulisci() { try? FileManager.default.removeItem(at: dir) }

    func url(_ nome: String) -> URL { dir.appendingPathComponent(nome) }

    func contenuto() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }
}

private let frequenza = 16_000

private func scriviWAV(_ url: URL, campioni: [Int16], lunghezzaInTesta: Bool = true) throws {
    var d = ScrittoreWAV.intestazione(byteDati: lunghezzaInTesta ? UInt32(campioni.count * 2) : 0)
    campioni.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
    try d.write(to: url)
}

private func leggiWAV(_ url: URL) throws -> [Int16] {
    let d = try Data(contentsOf: url)
    let n = max(0, d.count - 44) / 2
    return d.withUnsafeBytes { grezzi in
        (0..<n).map { grezzi.loadUnaligned(fromByteOffset: 44 + $0 * 2, as: Int16.self) }
    }
}

/// Silenzio con 10 ms di tono a 1 kHz che parte a `istante`.
private func conImpulso(secondi: Double, a istante: Double) -> [Int16] {
    var c = [Int16](repeating: 0, count: Int(secondi * Double(frequenza)))
    let inizio = Int(istante * Double(frequenza))
    for i in 0..<160 {
        c[inizio + i] = Int16(20_000 * sin(2 * Double.pi * 1_000 * Double(i) / Double(frequenza)))
    }
    return c
}

private func tono(secondi: Double) -> [Int16] {
    (0..<Int(secondi * Double(frequenza))).map { Int16(8_000 * sin(2 * Double.pi * 440 * Double($0) / Double(frequenza))) }
}

private func posizioneDelPicco(_ c: [Int16]) -> Int {
    var migliore = 0
    for i in c.indices where c[i].magnitude > c[migliore].magnitude { migliore = i }
    return migliore
}

@Test func andataERitornoConUnImpulso() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let wav = b.url("microfono.wav"), m4a = b.url("microfono.m4a"), ritorno = b.url("ritorno.wav")
    let originale = conImpulso(secondi: 5, a: 2)
    try scriviWAV(wav, campioni: originale)
    let primaDelWAV = try Data(contentsOf: wav)

    try await AudioCompresso.comprimi(wav, in: m4a)
    // Il WAV non si tocca.
    #expect(try Data(contentsOf: wav) == primaDelWAV)
    let durataM4A = try #require(AudioCompresso.durata(m4a: m4a))
    #expect(abs(durataM4A - 5) <= 0.2)

    try await AudioCompresso.espandi(m4a, in: ritorno)
    let espanso = try leggiWAV(ritorno)
    #expect(abs(Double(espanso.count) / Double(frequenza) - 5) <= 0.2)
    let istante = Double(posizioneDelPicco(espanso)) / Double(frequenza)
    #expect(abs(istante - 2) <= 0.05)
    #expect(espanso.contains { $0 != 0 })
    // Niente file provvisori rimasti.
    #expect(try b.contenuto() == ["microfono.m4a", "microfono.wav", "ritorno.wav"])
}

@Test func wavConLunghezzaInTestaAZeroSiLeggeDallaLunghezzaDelFile() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let wav = b.url("sistema.wav"), m4a = b.url("sistema.m4a"), ritorno = b.url("ritorno.wav")
    try scriviWAV(wav, campioni: tono(secondi: 3), lunghezzaInTesta: false)

    try await AudioCompresso.comprimi(wav, in: m4a)
    let durata = try #require(AudioCompresso.durata(m4a: m4a))
    #expect(abs(durata - 3) <= 0.2)
    try await AudioCompresso.espandi(m4a, in: ritorno)
    #expect(abs(Double(try leggiWAV(ritorno).count) / Double(frequenza) - 3) <= 0.2)
}

@Test func wavIllegibileNonLasciaFile() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let rotto = b.url("rotto.wav")
    try Data("non e' audio, solo testo qualsiasi".utf8).write(to: rotto)
    await #expect(throws: ErroreAudio.illeggibile) { try await AudioCompresso.comprimi(rotto, in: b.url("rotto.m4a")) }

    // Solo intestazione: vuoto.
    let vuoto = b.url("vuoto.wav")
    try scriviWAV(vuoto, campioni: [])
    await #expect(throws: ErroreAudio.illeggibile) { try await AudioCompresso.comprimi(vuoto, in: b.url("vuoto.m4a")) }

    // Mancante.
    await #expect(throws: ErroreAudio.illeggibile) { try await AudioCompresso.comprimi(b.url("assente.wav"), in: b.url("assente.m4a")) }

    #expect(try b.contenuto() == ["rotto.wav", "vuoto.wav"])
}

@Test func m4aIllegibileNonLasciaWAV() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let m4a = b.url("rotto.m4a")
    try Data(repeating: 7, count: 2_000).write(to: m4a)
    await #expect(throws: ErroreAudio.illeggibile) { try await AudioCompresso.espandi(m4a, in: b.url("rotto.wav")) }
    #expect(try b.contenuto() == ["rotto.m4a"])
}

@Test func m4aGiaPresenteSostituitoSoloAConversioneRiuscita() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let m4a = b.url("microfono.m4a")
    let vecchio = Data("m4a di prima".utf8)
    try vecchio.write(to: m4a)

    let rotto = b.url("rotto.wav")
    try Data("niente RIFF qui dentro".utf8).write(to: rotto)
    await #expect(throws: ErroreAudio.illeggibile) { try await AudioCompresso.comprimi(rotto, in: m4a) }
    #expect(try Data(contentsOf: m4a) == vecchio)

    let wav = b.url("microfono.wav")
    try scriviWAV(wav, campioni: tono(secondi: 2))
    try await AudioCompresso.comprimi(wav, in: m4a)
    #expect(try Data(contentsOf: m4a) != vecchio)
    let durata = try #require(AudioCompresso.durata(m4a: m4a))
    #expect(abs(durata - 2) <= 0.2)
    #expect(try b.contenuto() == ["microfono.m4a", "microfono.wav", "rotto.wav"])
}

@Test func annullataNonLasciaM4A() async throws {
    let b = try Banco(); defer { b.pulisci() }
    let wav = b.url("microfono.wav"), m4a = b.url("microfono.m4a")
    try scriviWAV(wav, campioni: tono(secondi: 30))
    let lavoro = Task { try await AudioCompresso.comprimi(wav, in: m4a) }
    lavoro.cancel()
    await #expect(throws: CancellationError.self) { try await lavoro.value }
    #expect(try b.contenuto() == ["microfono.wav"])
}

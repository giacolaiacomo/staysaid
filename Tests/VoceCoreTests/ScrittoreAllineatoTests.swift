import Foundation
import Testing
@testable import VoceCore

private func leggi(_ url: URL) throws -> [Int16] {
    let d = try Data(contentsOf: url).dropFirst(44)
    return Data(d).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
}
private func host(_ o: OrigineTempo, _ s: Double) -> UInt64 {
    var t = mach_timebase_info_data_t(); mach_timebase_info(&t)
    return o.host + UInt64(s * 1e9 * Double(t.denom) / Double(t.numer))
}
private func scrivi(_ s: ScrittoreAllineato, _ valore: Int16, secondi: Double, a h: UInt64) throws {
    try [Int16](repeating: valore, count: Int(secondi * 16_000)).withUnsafeBufferPointer { try s.scrivi($0, host: h) }
}

@Test func tracciaAllineataRiempieIBuchiEPareggiaLaFine() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let o = OrigineTempo()
    let s = try ScrittoreAllineato(url: url, origine: o)
    try scrivi(s, 1, secondi: 1, a: host(o, 2))
    try scrivi(s, 2, secondi: 1, a: host(o, 3.05)) // entro la tolleranza: attaccato
    try s.chiudi(a: host(o, 5))
    let c = try leggi(url)
    #expect(abs(c.count - 80_000) <= 2)
    #expect(abs((c.firstIndex(of: 1) ?? 0) - 32_000) <= 2)
    #expect(abs((c.firstIndex(of: 2) ?? 0) - 48_000) <= 2)
}

@Test func tracciaAllineataScartaICampioniInPiu() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let o = OrigineTempo()
    let s = try ScrittoreAllineato(url: url, origine: o)
    try scrivi(s, 1, secondi: 2, a: host(o, 0))
    try scrivi(s, 2, secondi: 1, a: host(o, 1.5))
    #expect(abs(s.durata - 2.5) < 0.001)
    try scrivi(s, 3, secondi: 0.2, a: host(o, 1))
    #expect(abs(s.durata - 2.5) < 0.001)
    try s.chiudi(a: host(o, 2))
    #expect(try leggi(url).count == Int((s.durata * 16_000).rounded()))
}

@Test func wavRimastoApertoSiRipara() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    var d = ScrittoreWAV.intestazione(byteDati: 0)
    d.append(Data(count: 32_001))
    try d.write(to: url)
    #expect(try ScrittoreWAV.ripara(url) == 1)
    let testa = try Data(contentsOf: url).prefix(44)
    #expect(testa == ScrittoreWAV.intestazione(byteDati: 32_000))
}

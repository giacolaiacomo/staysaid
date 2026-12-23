import Foundation
import Testing
@testable import VoceCore

/// Manual only, with STAYSAID_PROVA_VOCI=<wespeaker_v2.mlmodelc folder>: the real model on fake audio.
@Suite("impronta con il modello vero")
struct ImprontaVeraTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STAYSAID_PROVA_VOCI"] != nil))
    func ilModelloVeroDaUnImprontaDi256Numeri() async throws {
        let modello = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STAYSAID_PROVA_VOCI"]!, isDirectory: true)
        let cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voci-vere-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cartella) }
        let wav = cartella.appendingPathComponent("prova.wav")
        let scrittore = try ScrittoreWAV(url: wav)
        // 60 seconds: two «voices» made of different tones, 30 seconds each.
        for secondo in 0..<60 {
            let base = secondo < 30 ? 140.0 : 230.0
            try scrittore.scrivi((0..<16_000).map { n in
                let t = Double(secondo * 16_000 + n) / 16_000
                return Int16(6_000 * sin(2 * .pi * base * t) + 3_000 * sin(2 * .pi * base * 2.7 * t) * sin(2 * .pi * 3 * t))
            })
        }
        try scrittore.chiudi()
        let inizio = Date()
        let impronte = try await ImpronteCoreML(modello: modello).impronte(
            wav: wav, tratti: [1: [TrattoVoce(inizio: 0, fine: 30)], 2: [TrattoVoce(inizio: 30, fine: 60)], 3: [TrattoVoce(inizio: 0, fine: 4)]])
        print("impronte vere: \(impronte.keys.sorted()) in \(Int(Date().timeIntervalSince(inizio) * 1000)) ms")
        #expect(Set(impronte.keys) == [1, 2])
        for (_, v) in impronte {
            #expect(v.count == 256)
            #expect(abs(v.reduce(0) { $0 + $1 * $1 }.squareRoot() - 1) < 0.001)
        }
        let stessa = ConfrontoVoci.somiglianza(impronte[1]!, impronte[1]!)
        #expect(abs(stessa - 1) < 0.001)
        #expect(ConfrontoVoci.somiglianza(impronte[1]!, impronte[2]!) < 0.999)
    }
}

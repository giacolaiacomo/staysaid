import Foundation
import Testing
@testable import VoceCore

/// Without the real model: only what happens before querying it.
@Suite struct ImprontaVoceTests {
    private let cartella = FileManager.default.temporaryDirectory.appendingPathComponent("impronta-\(UUID().uuidString)", isDirectory: true)

    private var senzaModello: ImpronteCoreML {
        ImpronteCoreML(modello: cartella.appendingPathComponent("\(ImpronteCoreML.nomeModello).mlmodelc", isDirectory: true))
    }

    @Test func senzaTrattiNonCaricaIlModello() async throws {
        let impronte = try await senzaModello.impronte(wav: cartella.appendingPathComponent("manca.wav"), tratti: [:])
        #expect(impronte == [:])
    }

    @Test func senzaModelloLanciaUnErrore() async throws {
        defer { try? FileManager.default.removeItem(at: cartella) }
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        // Twelve seconds of silence: the WAV is fine, only the model is missing.
        let campioni = [Int16](repeating: 0, count: 12 * LettoreWAV.frequenza)
        var dati = ScrittoreWAV.intestazione(byteDati: UInt32(campioni.count * 2))
        campioni.withUnsafeBufferPointer { dati.append(Data(buffer: $0)) }
        let wav = cartella.appendingPathComponent("sistema.wav")
        try dati.write(to: wav)

        let calcolo = senzaModello
        await #expect(throws: (any Error).self) {
            _ = try await calcolo.impronte(wav: wav, tratti: [1: [TrattoVoce(inizio: 0, fine: 12)]])
        }
    }
}

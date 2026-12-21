import CryptoKit
import Foundation
import Testing
@testable import VoceCore

@Suite struct ScaricaModelliTests {
    private let cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voce-scarica-\(UUID().uuidString)")

    private func modello(_ contenuto: Data, impronta: String? = nil, byte: Int64? = nil) throws -> ModelloRemoto {
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        let sorgente = cartella.appendingPathComponent("sorgente.bin")
        try contenuto.write(to: sorgente)
        let sha = SHA256.hash(data: contenuto).map { String(format: "%02x", $0) }.joined()
        return ModelloRemoto(nome: "prova", indirizzo: sorgente, destinazione: cartella.appendingPathComponent("modelli/prova.gguf"),
                             byte: byte ?? Int64(contenuto.count), sha256: impronta ?? sha)
    }

    @Test func scaricaControllaEMetteAlSuoPosto() async throws {
        defer { try? FileManager.default.removeItem(at: cartella) }
        let dati = Data((0..<300_000).map { UInt8($0 % 251) })
        let m = try modello(dati)
        try await ScaricaModelli.scarica(m) { _ in }
        #expect(try Data(contentsOf: m.destinazione) == dati)
        #expect(!FileManager.default.fileExists(atPath: m.parziale.path))
        // Gia' presente: non si tocca.
        try await ScaricaModelli.scarica(m) { _ in }
        #expect(m.presente)
    }

    @Test func contenutoDiversoSiButta() async throws {
        defer { try? FileManager.default.removeItem(at: cartella) }
        let m = try modello(Data(repeating: 7, count: 5_000), impronta: String(repeating: "0", count: 64))
        await #expect(throws: ErroreScaricamento.contenutoDiverso) { try await ScaricaModelli.scarica(m) { _ in } }
        #expect(!m.presente)
        #expect(!FileManager.default.fileExists(atPath: m.parziale.path))
    }

    @Test func fileTroncatoRestaDaRiprendere() async throws {
        defer { try? FileManager.default.removeItem(at: cartella) }
        let m = try modello(Data(repeating: 7, count: 5_000), byte: 9_000)
        await #expect(throws: ErroreScaricamento.interrotto) { try await ScaricaModelli.scarica(m) { _ in } }
        #expect(!m.presente)
        #expect(ScaricaModelli.dimensione(m.parziale) == 5_000)
    }

    @Test func parzialeGiaCompletoNonRiscarica() async throws {
        defer { try? FileManager.default.removeItem(at: cartella) }
        let dati = Data(repeating: 3, count: 4_000)
        let m = try modello(dati)
        try FileManager.default.createDirectory(at: m.destinazione.deletingLastPathComponent(), withIntermediateDirectories: true)
        try dati.write(to: m.parziale)
        try FileManager.default.removeItem(at: m.indirizzo)
        try await ScaricaModelli.scarica(m) { _ in }
        #expect(try Data(contentsOf: m.destinazione) == dati)
    }
}

/// Prova vera sulla rete, solo a richiesta: VOCE_PROVA_RETE=<file locale del modello piccolo>.
/// Mette sul disco la prima meta' e controlla che il resto arrivi con la ripresa.
@Suite struct ScaricaModelliReteTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOCE_PROVA_RETE"] != nil))
    func riprendeDaMeta() async throws {
        let locale = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VOCE_PROVA_RETE"]!)
        let cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voce-rete-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cartella) }
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        let m = ModelloRemoto(nome: "parlanti",
                              indirizzo: URL(string: "https://huggingface.co/handy-computer/Nemotron-3-Diarization-gguf/resolve/main/Nemotron-3-Diarization-Q8_0.gguf")!,
                              destinazione: cartella.appendingPathComponent("parlanti.gguf"), byte: 108_664_384,
                              sha256: "8bb6dbb3de10c94f2b413e83e0219f6a7c4a86e3a9be3074e2b46e17b9770028")
        let lettore = try FileHandle(forReadingFrom: locale)
        try (lettore.read(upToCount: 60_000_000) ?? Data()).write(to: m.parziale)
        try lettore.close()
        try await ScaricaModelli.scarica(m) { _ in }
        #expect(ScaricaModelli.dimensione(m.destinazione) == m.byte)
    }
}

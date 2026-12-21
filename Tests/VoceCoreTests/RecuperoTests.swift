import Foundation
import Testing
@testable import VoceCore

@Test func audioSenzaVoceTornaInCronologia() async throws {
    let cartella = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cartella) }
    let id = UUID(), corto = UUID()
    let primo = try Archivio(cartella: cartella)
    try Data(count: 44 + 64_000).write(to: await primo.fileAudio(per: id))
    try Data(count: 44).write(to: await primo.fileAudio(per: corto))

    let trovate = await (try Archivio(cartella: cartella)).dettature()
    #expect(trovate.map(\.id) == [id])
    #expect(trovate.first?.durata == 2)
    #expect(trovate.first?.testo == nil)
    // Una terza apertura non la raddoppia.
    #expect(await (try Archivio(cartella: cartella)).dettature().count == 1)
}

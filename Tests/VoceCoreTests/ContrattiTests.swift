import Foundation
import Testing
@testable import VoceCore

@Test func richiestaVaETornaSuUnaRiga() throws {
    let r = Richiesta(audio: "/tmp/a b.wav", stile: .pulito)
    let d = try JSONEncoder().encode(r)
    #expect(!d.contains(10))
    #expect(try JSONDecoder().decode(Richiesta.self, from: d).id == r.id)
}

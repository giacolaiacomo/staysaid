import CoreGraphics
import Testing
@testable import VoceCore

@Suite("segno di Voce")
struct SegnoVoceTests {
    @Test("sta dentro il riquadro, centrato, senza deformarsi")
    func centrato() {
        let riquadro = CGRect(x: 10, y: 20, width: 200, height: 200)
        let b = SegnoVoce.percorso(in: riquadro).boundingBox
        #expect(b.minX >= riquadro.minX - 0.01 && b.maxX <= riquadro.maxX + 0.01)
        #expect(b.minY >= riquadro.minY - 0.01 && b.maxY <= riquadro.maxY + 0.01)
        #expect(abs(b.midX - riquadro.midX) < 0.01 && abs(b.midY - riquadro.midY) < 0.01)
        #expect(abs(b.width / b.height - SegnoVoce.proporzione) < 0.001)
        #expect(abs(b.height - 200) < 0.01)
    }

    @Test("è più alto che largo")
    func proporzione() {
        #expect(SegnoVoce.proporzione > 0.6 && SegnoVoce.proporzione < 0.9)
    }
}

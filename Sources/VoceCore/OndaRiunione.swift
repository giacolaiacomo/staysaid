import Foundation

/// The shape of a meeting in a few bars: how loud the talking is and whether it's you or the others.
/// Computed once from the audio and kept next to the tracks.
public struct OndaRiunione: Codable, Equatable, Sendable {
    public static let nomeFile = "onda.json"
    public static let barre = 120

    /// From 0 to 1, one per bar.
    public let livelli: [Float]
    /// For each bar: it's mostly you speaking there.
    public let tu: [Bool]

    public init(livelli: [Float], tu: [Bool]) { self.livelli = livelli; self.tu = tu }

    /// `microfono` and `sistema`: volume per window, as returned by `MiscelaRiunione.volumi`.
    public static func calcola(microfono: [Float], sistema: [Float]) -> OndaRiunione {
        let esito = MiscelaRiunione.calcola(microfono: microfono, sistema: sistema)
        let n = max(microfono.count, sistema.count)
        guard n > 0 else { return OndaRiunione(livelli: [], tu: []) }
        var livelli: [Float] = [], tu: [Bool] = []
        for b in 0..<barre {
            let da = b * n / barre, a = max(da + 1, (b + 1) * n / barre)
            var forte: Float = 0, miei = 0, loro = 0
            for i in da..<min(a, n) {
                if i < microfono.count, esito.microfonoAperto[i] { forte = max(forte, microfono[i] * esito.guadagnoMicrofono); miei += 1 }
                if i < sistema.count { forte = max(forte, sistema[i] * esito.guadagnoSistema); if esito.sistemaAttivo[i] { loro += 1 } }
            }
            livelli.append(forte)
            tu.append(miei > loro)
        }
        // Scaled to the tallest of the normal bars; the square root keeps quiet voices readable too.
        let alto = max(livelli.sorted()[livelli.count * 95 / 100], 1e-5)
        return OndaRiunione(livelli: livelli.map { (min(1, $0 / alto)).squareRoot() }, tu: tu)
    }
}

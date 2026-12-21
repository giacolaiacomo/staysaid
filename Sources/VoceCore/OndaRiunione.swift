import Foundation

/// La forma di una riunione in poche barre: quanto forte si parla e se parli tu o gli altri.
/// Si calcola una volta dall'audio e si tiene accanto alle tracce.
public struct OndaRiunione: Codable, Equatable, Sendable {
    public static let nomeFile = "onda.json"
    public static let barre = 120

    /// Da 0 a 1, una per barra.
    public let livelli: [Float]
    /// Per ogni barra: li' parli soprattutto tu.
    public let tu: [Bool]

    public init(livelli: [Float], tu: [Bool]) { self.livelli = livelli; self.tu = tu }

    /// `microfono` e `sistema`: volume per finestra, come li da' `MiscelaRiunione.volumi`.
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
        // In scala sulla barra piu' alta tra le normali; la radice rende leggibili anche le voci basse.
        let alto = max(livelli.sorted()[livelli.count * 95 / 100], 1e-5)
        return OndaRiunione(livelli: livelli.map { (min(1, $0 / alto)).squareRoot() }, tu: tu)
    }
}

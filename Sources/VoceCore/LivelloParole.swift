import Foundation

/// How loud each word sounds in a track.
public enum LivelloParole {
    /// For each word, the highest level over 0.1 s windows, from 0 to 1. Reads only the words' stretches.
    public static func picchi(_ parole: [Parola], audio: URL) throws -> [Float] {
        let wav = try LettoreWAV(audio)
        let f = Double(LettoreWAV.frequenza)
        let finestra = LettoreWAV.frequenza / 10, passo = LettoreWAV.frequenza / 40
        return try parole.map { p in
            let da = max(0, Int(p.inizio * f))
            let a = max(da + finestra, Int(p.fine * f))
            let c = try wav.leggi(da: da, quanti: a - da)
            guard !c.isEmpty else { return 0 }
            var massimo: Float = 0
            var i = 0
            repeat {
                let fine = min(c.count, i + finestra)
                var somma: Float = 0
                for k in i..<fine { somma += c[k] * c[k] }
                massimo = max(massimo, (somma / Float(fine - i)).squareRoot())
                i += passo
            } while i + finestra <= c.count
            return massimo
        }
    }
}

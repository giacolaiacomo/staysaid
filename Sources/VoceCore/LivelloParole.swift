import Foundation

/// Quanto forte si sente ogni parola in una traccia.
public enum LivelloParole {
    /// Per ogni parola il livello più alto su finestre di 0,1 s, da 0 a 1. Legge solo i tratti delle parole.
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

import Foundation

/// Il testo di una riunione riletto dal suo file: serve al lettore dentro l'app.
/// Su disco resta solo il Markdown scritto da `ComponiRiunione.markdown`, che la persona puo' anche correggere a mano.
public struct TestoRiunione: Equatable, Sendable {
    public struct Riga: Identifiable, Equatable, Sendable {
        public let id: Int
        /// Secondi dall'inizio della registrazione: gli stessi dell'audio.
        public let tempo: TimeInterval
        /// Chi parla; nil per un segno o una pausa.
        public let chi: String?
        public var testo: String
    }

    public var righe: [Riga]

    public init(righe: [Riga]) { self.righe = righe }

    /// Le persone che parlano, nell'ordine in cui compaiono.
    public var persone: [String] {
        var viste: [String] = []
        for riga in righe { if let chi = riga.chi, !viste.contains(chi) { viste.append(chi) } }
        return viste
    }

    /// Legge le righe `[mm:ss] **Nome:** testo` e `[mm:ss] — Segno —`. Una riga senza tempo, aggiunta a mano,
    /// continua la battuta di prima; l'intestazione (titolo, durata, codice) si salta.
    public static func leggi(_ markdown: String) -> TestoRiunione {
        var righe: [Riga] = []
        for grezza in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let riga = grezza.trimmingCharacters(in: .whitespaces)
            guard let (tempo, resto) = conTempo(riga) else {
                if !righe.isEmpty, righe[righe.count - 1].chi != nil { righe[righe.count - 1].testo += "\n" + riga }
                continue
            }
            if resto.hasPrefix("**"), let fine = resto.range(of: ":**") {
                let chi = String(resto[resto.index(resto.startIndex, offsetBy: 2)..<fine.lowerBound])
                let testo = resto[fine.upperBound...].trimmingCharacters(in: .whitespaces)
                righe.append(Riga(id: righe.count, tempo: tempo, chi: chi, testo: testo))
            } else {
                let testo = resto.trimmingCharacters(in: CharacterSet(charactersIn: "—– ").union(.whitespaces))
                righe.append(Riga(id: righe.count, tempo: tempo, chi: nil, testo: testo))
            }
        }
        return TestoRiunione(righe: righe)
    }

    /// `[mm:ss] resto`, con i minuti che possono superare 59.
    private static func conTempo(_ riga: String) -> (TimeInterval, String)? {
        guard riga.hasPrefix("["), let chiude = riga.firstIndex(of: "]") else { return nil }
        let pezzi = riga[riga.index(after: riga.startIndex)..<chiude].split(separator: ":")
        guard pezzi.count == 2, let minuti = Int(pezzi[0]), let secondi = Int(pezzi[1]), minuti >= 0, (0..<60).contains(secondi) else { return nil }
        return (TimeInterval(minuti * 60 + secondi), riga[riga.index(after: chiude)...].trimmingCharacters(in: .whitespaces))
    }
}

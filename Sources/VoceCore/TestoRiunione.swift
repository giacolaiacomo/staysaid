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

    /// Lo stesso Markdown con una battuta corretta: il testo, chi parla, o tutti e due. Il minuto resta com'e'.
    /// `riga` e' l'`id` dato da `leggi`. Nil se la riga non c'e', non e' una battuta, o non cambia niente.
    public static func corretto(_ markdown: String, riga: Int, testo nuovoTesto: String? = nil, chi nuovoChi: String? = nil) -> String? {
        guard let attuale = leggi(markdown).righe.first(where: { $0.id == riga }), let chiPrima = attuale.chi else { return nil }
        var linee = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var numero = -1, inizio: Int?, fine = linee.count
        for (n, linea) in linee.enumerated() where conTempo(linea.trimmingCharacters(in: .whitespaces)) != nil {
            numero += 1
            if numero == riga { inizio = n } else if numero > riga { fine = n; break }
        }
        guard let inizio else { return nil }
        // Le righe vuote in fondo non sono della battuta: restano dove sono.
        while fine > inizio + 1, linee[fine - 1].trimmingCharacters(in: .whitespaces).isEmpty { fine -= 1 }

        // Una battuta sta su una riga sola: gli a capo diventano spazi, e il nome non puo' chiudere l'etichetta.
        let testo = (nuovoTesto ?? attuale.testo).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        let nome = (nuovoChi ?? chiPrima).replacingOccurrences(of: "*", with: "").replacingOccurrences(of: ":", with: "")
            .split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !testo.isEmpty, !nome.isEmpty, testo != attuale.testo || nome != chiPrima else { return nil }
        let prima = linee[inizio].trimmingCharacters(in: .whitespaces)
        guard let chiude = prima.firstIndex(of: "]") else { return nil }
        linee.replaceSubrange(inizio..<fine, with: ["\(prima[...chiude]) **\(nome):** \(testo)"])
        return linee.joined(separator: "\n")
    }

    /// `[mm:ss] resto`, con i minuti che possono superare 59.
    private static func conTempo(_ riga: String) -> (TimeInterval, String)? {
        guard riga.hasPrefix("["), let chiude = riga.firstIndex(of: "]") else { return nil }
        let pezzi = riga[riga.index(after: riga.startIndex)..<chiude].split(separator: ":")
        guard pezzi.count == 2, let minuti = Int(pezzi[0]), let secondi = Int(pezzi[1]), minuti >= 0, (0..<60).contains(secondi) else { return nil }
        return (TimeInterval(minuti * 60 + secondi), riga[riga.index(after: chiude)...].trimmingCharacters(in: .whitespaces))
    }
}

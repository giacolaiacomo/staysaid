import Foundation

/// The text of a meeting read back from its file: used by the in-app reader.
/// Only the Markdown written by `ComponiRiunione.markdown` stays on disk, and the user can also edit it by hand.
public struct TestoRiunione: Equatable, Sendable {
    public struct Riga: Identifiable, Equatable, Sendable {
        public let id: Int
        /// Seconds from the start of the recording: same as the audio.
        public let tempo: TimeInterval
        /// Who speaks; nil for a mark or a pause.
        public let chi: String?
        public var testo: String
    }

    public var righe: [Riga]

    public init(righe: [Riga]) { self.righe = righe }

    /// The people who speak, in order of appearance.
    public var persone: [String] {
        var viste: [String] = []
        for riga in righe { if let chi = riga.chi, !viste.contains(chi) { viste.append(chi) } }
        return viste
    }

    /// Reads the lines `[mm:ss] **Name:** text` and `[mm:ss] — Segno —`. A line without a time, added by hand,
    /// continues the previous line; the header (title, duration, code) is skipped.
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

    /// The same Markdown with one line corrected: the text, the speaker, or both. The minute stays as is.
    /// `riga` is the `id` given by `leggi`. Nil if the line does not exist, is not a transcript line, or nothing changes.
    public static func corretto(_ markdown: String, riga: Int, testo nuovoTesto: String? = nil, chi nuovoChi: String? = nil) -> String? {
        guard let attuale = leggi(markdown).righe.first(where: { $0.id == riga }), let chiPrima = attuale.chi else { return nil }
        var linee = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var numero = -1, inizio: Int?, fine = linee.count
        for (n, linea) in linee.enumerated() where conTempo(linea.trimmingCharacters(in: .whitespaces)) != nil {
            numero += 1
            if numero == riga { inizio = n } else if numero > riga { fine = n; break }
        }
        guard let inizio else { return nil }
        // Trailing empty lines do not belong to the transcript line: they stay where they are.
        while fine > inizio + 1, linee[fine - 1].trimmingCharacters(in: .whitespaces).isEmpty { fine -= 1 }

        // A transcript line stays on one row: line breaks become spaces, and the name cannot close the label.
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

    /// `[mm:ss] rest`, with minutes that can go past 59.
    private static func conTempo(_ riga: String) -> (TimeInterval, String)? {
        guard riga.hasPrefix("["), let chiude = riga.firstIndex(of: "]") else { return nil }
        let pezzi = riga[riga.index(after: riga.startIndex)..<chiude].split(separator: ":")
        guard pezzi.count == 2, let minuti = Int(pezzi[0]), let secondi = Int(pezzi[1]), minuti >= 0, (0..<60).contains(secondi) else { return nil }
        return (TimeInterval(minuti * 60 + secondi), riga[riga.index(after: chiude)...].trimmingCharacters(in: .whitespaces))
    }
}

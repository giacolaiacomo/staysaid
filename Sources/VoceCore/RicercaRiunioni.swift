import Foundation

/// The lines of a meeting that contain the searched text.
public struct TrovataRiunione: Equatable, Sendable {
    public struct Brano: Identifiable, Equatable, Sendable {
        public var id: Int { riga.id }
        public let riga: TestoRiunione.Riga
        /// A piece of the line around the match, on a single line.
        public let ritaglio: String
    }

    /// The first ones, in the order they were said.
    public let brani: [Brano]
    /// How many lines contain it in total.
    public let totale: Int
}

/// Searches inside meeting texts. Files are reread only when they change: the user may edit them by hand.
public actor RicercaRiunioni {
    private var letti: [String: (modifica: Date, testo: TestoRiunione)] = [:]

    public init() {}

    /// For each meeting with a text, the lines containing `cercato` (ignoring case and accents).
    public func cerca(_ cercato: String, in riunioni: [Riunione], brani massimo: Int = 3) -> [UUID: TrovataRiunione] {
        let cercato = cercato.trimmingCharacters(in: .whitespaces)
        guard cercato.count >= 2 else { return [:] }
        var uscita: [UUID: TrovataRiunione] = [:]
        for riunione in riunioni {
            guard let percorso = riunione.testo, let testo = testo(percorso) else { continue }
            if let trovata = Self.cerca(cercato, in: testo, brani: massimo) { uscita[riunione.id] = trovata }
        }
        return uscita
    }

    static func cerca(_ cercato: String, in testo: TestoRiunione, brani massimo: Int) -> TrovataRiunione? {
        var brani: [TrovataRiunione.Brano] = []
        var totale = 0
        for riga in testo.righe where riga.chi != nil {
            guard let punto = riga.testo.range(of: cercato, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            totale += 1
            if brani.count < massimo { brani.append(.init(riga: riga, ritaglio: ritaglio(riga.testo, intorno: punto))) }
        }
        return totale == 0 ? nil : TrovataRiunione(brani: brani, totale: totale)
    }

    /// Some forty characters before and a hundred after, cut at spaces.
    static func ritaglio(_ testo: String, intorno punto: Range<String.Index>) -> String {
        var da = testo.index(punto.lowerBound, offsetBy: -40, limitedBy: testo.startIndex) ?? testo.startIndex
        var a = testo.index(punto.upperBound, offsetBy: 100, limitedBy: testo.endIndex) ?? testo.endIndex
        if da > testo.startIndex, let spazio = testo[da..<punto.lowerBound].firstIndex(of: " ") { da = testo.index(after: spazio) }
        if a < testo.endIndex, let spazio = testo[punto.upperBound..<a].lastIndex(of: " ") { a = spazio }
        let pezzo = testo[da..<a].replacingOccurrences(of: "\n", with: " ")
        return (da > testo.startIndex ? "…" : "") + pezzo + (a < testo.endIndex ? "…" : "")
    }

    private func testo(_ percorso: String) -> TestoRiunione? {
        guard let modifica = (try? FileManager.default.attributesOfItem(atPath: percorso))?[.modificationDate] as? Date else {
            letti[percorso] = nil
            return nil
        }
        if let letto = letti[percorso], letto.modifica == modifica { return letto.testo }
        guard let contenuto = try? String(contentsOfFile: percorso, encoding: .utf8) else { return nil }
        let testo = TestoRiunione.leggi(contenuto)
        letti[percorso] = (modifica, testo)
        return testo
    }
}

extension TestoRiunione {
    /// The text to paste into an assistant (ChatGPT, Claude…): the summary request and the lines below it.
    /// Staysaid sends nothing: it just copies it.
    public func perAssistente(titolo: String, richiesta: String) -> String {
        let battute = righe.compactMap { riga -> String? in
            guard let chi = riga.chi else { return nil }
            let secondi = max(0, Int(riga.tempo))
            return String(format: "[%02d:%02d] ", secondi / 60, secondi % 60) + "\(chi): \(riga.testo)"
        }
        return "\(richiesta)\n\n# \(titolo)\n\n" + battute.joined(separator: "\n")
    }
}

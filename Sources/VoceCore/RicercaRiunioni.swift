import Foundation

/// Le battute di una riunione che contengono il testo cercato.
public struct TrovataRiunione: Equatable, Sendable {
    public struct Brano: Identifiable, Equatable, Sendable {
        public var id: Int { riga.id }
        public let riga: TestoRiunione.Riga
        /// Un pezzo della battuta intorno al punto trovato, su una riga sola.
        public let ritaglio: String
    }

    /// Le prime, nell'ordine in cui sono state dette.
    public let brani: [Brano]
    /// Quante battute lo contengono in tutto.
    public let totale: Int
}

/// Cerca dentro i testi delle riunioni. I file si rileggono solo quando cambiano: la persona li puo' correggere a mano.
public actor RicercaRiunioni {
    private var letti: [String: (modifica: Date, testo: TestoRiunione)] = [:]

    public init() {}

    /// Per ogni riunione con un testo, le battute che contengono `cercato` (senza badare a maiuscole e accenti).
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

    /// Una quarantina di caratteri prima e un centinaio dopo, tagliati sugli spazi.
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
    /// Il testo da incollare in un assistente (ChatGPT, Claude…): la richiesta di riassunto e sotto le battute.
    /// Staysaid non manda niente: lo copia e basta.
    public func perAssistente(titolo: String, richiesta: String) -> String {
        let battute = righe.compactMap { riga -> String? in
            guard let chi = riga.chi else { return nil }
            let secondi = max(0, Int(riga.tempo))
            return String(format: "[%02d:%02d] ", secondi / 60, secondi % 60) + "\(chi): \(riga.testo)"
        }
        return "\(richiesta)\n\n# \(titolo)\n\n" + battute.joined(separator: "\n")
    }
}

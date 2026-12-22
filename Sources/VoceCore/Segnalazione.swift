import Foundation

/// Una segnalazione scritta da chi usa Vocely: le sue parole piu' i dati tecnici che si vedono sullo schermo.
/// Vocely non la manda da sola: apre la pagina di GitHub gia' compilata, o copia il testo.
public struct Segnalazione: Equatable, Sendable {
    public enum Tipo: String, CaseIterable, Sendable { case problema = "Problema", idea = "Idea" }

    public var tipo: Tipo
    public var parole: String
    /// Righe «nome: valore». Mai nomi di persone, titoli, testi dettati o nomi di dispositivi.
    public var dati: [String]

    public init(tipo: Tipo, parole: String, dati: [String]) {
        self.tipo = tipo; self.parole = parole; self.dati = dati
    }

    static let pagina = "https://github.com/giacolaiacomo/vocely/issues/new"
    /// Oltre circa 8 kB GitHub rifiuta l'indirizzo.
    static let lunghezzaMassima = 7_000

    private var pulite: String { parole.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// La prima riga, corta.
    public var titolo: String {
        let riga = pulite.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let corta = riga.count > 70 ? riga.prefix(69).trimmingCharacters(in: .whitespaces) + "…" : riga
        return (tipo == .problema ? "Bug: " : "Idea: ") + corta
    }

    public var testo: String { testo(pulite) }

    private func testo(_ parole: String) -> String {
        dati.isEmpty ? parole : parole + "\n\n---\n" + dati.map { "- " + $0 }.joined(separator: "\n")
    }

    /// La pagina di GitHub gia' compilata. Se il testo e' troppo lungo per un indirizzo si taglia in fondo, i dati restano.
    public var indirizzo: URL? {
        var parole = pulite
        while true {
            let intero = parole.count == pulite.count
            guard var c = URLComponents(string: Self.pagina) else { return nil }
            c.queryItems = [URLQueryItem(name: "title", value: titolo), URLQueryItem(name: "body", value: testo(intero ? parole : parole + "…"))]
            // Per GitHub un «+» nell'indirizzo e' uno spazio.
            let query = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            c.percentEncodedQuery = query
            guard let url = c.url else { return nil }
            if url.absoluteString.utf8.count <= Self.lunghezzaMassima || parole.isEmpty { return url }
            parole = String(parole.prefix(parole.count * 4 / 5))
        }
    }
}

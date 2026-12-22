import Foundation

/// Una segnalazione scritta da chi usa Staysaid: le sue parole piu' i dati tecnici che si possono leggere sullo schermo.
/// Parte solo quando si preme «Invia», e solo questo: arriva a servizio/segnala.js, che la mette in un repo privato.
public struct Segnalazione: Codable, Equatable, Sendable {
    public enum Tipo: String, Codable, CaseIterable, Sendable { case problema, idea }

    public var tipo: Tipo
    public var parole: String
    /// Facoltativo: dove rispondere.
    public var contatto: String
    /// Righe «nome: valore». Mai nomi di persone, titoli, testi dettati o nomi di dispositivi.
    public var dati: [String]

    public init(tipo: Tipo, parole: String, contatto: String = "", dati: [String]) {
        self.tipo = tipo; self.parole = parole; self.contatto = contatto; self.dati = dati
    }

    public enum Errore: Error, Equatable { case troppe, nonConsegnata }

    public static let servizio = URL(string: "https://vocely.gianlucola.it/segnala")!
    /// Il servizio rifiuta corpi piu' grandi.
    static let caratteriMassimi = 15_000

    var richiesta: URLRequest {
        var r = URLRequest(url: Self.servizio, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        var pulita = self
        pulita.parole = String(parole.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.caratteriMassimi))
        pulita.contatto = contatto.trimmingCharacters(in: .whitespacesAndNewlines)
        r.httpBody = try? JSONEncoder().encode(pulita)
        return r
    }

    static func esito(stato: Int) throws(Errore) {
        switch stato {
        case 201: return
        case 429: throw .troppe
        default: throw .nonConsegnata
        }
    }

    public func manda() async throws(Errore) {
        // Sessione senza cookie ne' cache: del passaggio non resta niente sul Mac.
        let sessione = URLSession(configuration: .ephemeral)
        defer { sessione.finishTasksAndInvalidate() }
        guard let (_, risposta) = try? await sessione.data(for: richiesta) else { throw .nonConsegnata }
        try Self.esito(stato: (risposta as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

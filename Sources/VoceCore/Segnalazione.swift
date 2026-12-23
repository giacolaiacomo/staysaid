import Foundation

/// A report written by a Staysaid user: their words plus the technical data that can be read on screen.
/// It is sent only when «Invia» is pressed, and only this: it reaches servizio/segnala.js, which files it in a private repo.
public struct Segnalazione: Codable, Equatable, Sendable {
    public enum Tipo: String, Codable, CaseIterable, Sendable { case problema, idea }

    public var tipo: Tipo
    public var parole: String
    /// Optional: where to reply.
    public var contatto: String
    /// «name: value» lines. Never people's names, titles, dictated text or device names.
    public var dati: [String]

    public init(tipo: Tipo, parole: String, contatto: String = "", dati: [String]) {
        self.tipo = tipo; self.parole = parole; self.contatto = contatto; self.dati = dati
    }

    public enum Errore: Error, Equatable { case troppe, nonConsegnata }

    public static let servizio = URL(string: "https://staysaid.gianlucola.it/segnala")!
    /// The service rejects larger bodies.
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
        // Session without cookies or cache: nothing of the exchange is left on the Mac.
        let sessione = URLSession(configuration: .ephemeral)
        defer { sessione.finishTasksAndInvalidate() }
        guard let (_, risposta) = try? await sessione.data(for: richiesta) else { throw .nonConsegnata }
        try Self.esito(stato: (risposta as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

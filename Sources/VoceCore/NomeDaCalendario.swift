import Foundation

/// A calendar event, as far as needed to name a meeting.
public struct EventoCalendario: Equatable, Sendable {
    public let titolo: String
    public let inizio: Date
    public let fine: Date
    public let tuttoIlGiorno: Bool
    /// The person declined the invitation.
    public let rifiutato: Bool
    public init(titolo: String, inizio: Date, fine: Date, tuttoIlGiorno: Bool = false, rifiutato: Bool = false) {
        self.titolo = titolo; self.inizio = inizio; self.fine = fine
        self.tuttoIlGiorno = tuttoIlGiorno; self.rifiutato = rifiutato
    }
}

/// Picks the event that a recording starting now belongs to.
public enum NomeDaCalendario {
    /// People also join a call a bit before the scheduled time.
    public static let anticipo: TimeInterval = 15 * 60
    /// Two events starting closer together than this can't be told apart.
    static let scartoMinimo: TimeInterval = 60

    /// The title of the event in progress, or about to start. With several events, the one starting closest
    /// to now wins; if two start together, none is picked. Nil if nothing is certain.
    public static func scegli(_ eventi: [EventoCalendario], adesso: Date) -> String? {
        let candidati = eventi
            .filter { !$0.tuttoIlGiorno && !$0.rifiutato && Riunione.nomePulito($0.titolo) != nil }
            .filter { $0.inizio.addingTimeInterval(-anticipo) <= adesso && adesso < $0.fine }
            .sorted { abs($0.inizio.timeIntervalSince(adesso)) < abs($1.inizio.timeIntervalSince(adesso)) }
        guard let primo = candidati.first else { return nil }
        if candidati.count > 1 {
            let scarto = abs(candidati[1].inizio.timeIntervalSince(adesso)) - abs(primo.inizio.timeIntervalSince(adesso))
            guard scarto >= scartoMinimo else { return nil }
        }
        return Riunione.nomePulito(primo.titolo)
    }
}

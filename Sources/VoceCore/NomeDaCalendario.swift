import Foundation

/// Un evento del calendario, per quel che serve a dare un nome a una riunione.
public struct EventoCalendario: Equatable, Sendable {
    public let titolo: String
    public let inizio: Date
    public let fine: Date
    public let tuttoIlGiorno: Bool
    /// La persona ha risposto di no all'invito.
    public let rifiutato: Bool
    public init(titolo: String, inizio: Date, fine: Date, tuttoIlGiorno: Bool = false, rifiutato: Bool = false) {
        self.titolo = titolo; self.inizio = inizio; self.fine = fine
        self.tuttoIlGiorno = tuttoIlGiorno; self.rifiutato = rifiutato
    }
}

/// Sceglie l'evento a cui appartiene una registrazione che comincia adesso.
public enum NomeDaCalendario {
    /// Si entra in chiamata anche un po' prima dell'ora.
    public static let anticipo: TimeInterval = 15 * 60
    /// Due eventi che cominciano a meno di cosi' l'uno dall'altro non si distinguono.
    static let scartoMinimo: TimeInterval = 60

    /// Il titolo dell'evento in corso, o che sta per cominciare. Con piu' eventi vince quello che comincia piu' vicino
    /// ad adesso; se due cominciano insieme non si sceglie. Nil se non c'e' niente di sicuro.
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

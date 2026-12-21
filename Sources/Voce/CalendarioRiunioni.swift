import EventKit
import Foundation
import VoceCore

/// Legge dal Calendario del Mac il titolo dell'evento in corso, per dare il nome a una riunione.
/// Solo titolo e orari, e solo sul Mac.
@MainActor
enum CalendarioRiunioni {
    private static let calendario = EKEventStore()

    static var permesso: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    /// Mostra la domanda di macOS, la prima volta.
    @discardableResult
    static func chiedi() async -> Bool {
        (try? await calendario.requestFullAccessToEvents()) ?? false
    }

    /// Gli eventi di oggi ancora da cominciare o in corso, in ordine: solo titolo e ora d'inizio. Vuoto senza permesso.
    static func oggi(adesso: Date = Date()) -> [(titolo: String, inizio: Date)] {
        guard permesso == .fullAccess else { return [] }
        let fine = Calendar.current.startOfDay(for: adesso).addingTimeInterval(24 * 3600)
        return calendario.events(matching: calendario.predicateForEvents(withStart: adesso, end: fine, calendars: nil))
            .filter { e in
                !e.isAllDay && e.status != .canceled && e.endDate > adesso
                    && e.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined
            }
            .sorted { $0.startDate < $1.startDate }
            .map { (($0.title ?? "").trimmingCharacters(in: .whitespaces), $0.startDate) }
            .filter { !$0.0.isEmpty }
    }

    /// Il titolo dell'evento a cui appartiene una registrazione cominciata ad `adesso`. Nil senza permesso o senza un evento sicuro.
    static func titolo(adesso: Date) -> String? {
        guard permesso == .fullAccess else { return nil }
        // Mezza giornata indietro: una riunione lunga cominciata da ore e' ancora in corso.
        let cerca = calendario.predicateForEvents(withStart: adesso.addingTimeInterval(-12 * 3600),
                                                  end: adesso.addingTimeInterval(NomeDaCalendario.anticipo), calendars: nil)
        let eventi = calendario.events(matching: cerca).map { e in
            let rifiutato = e.status == .canceled
                || e.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined
            return EventoCalendario(titolo: e.title ?? "", inizio: e.startDate, fine: e.endDate,
                                    tuttoIlGiorno: e.isAllDay, rifiutato: rifiutato)
        }
        return NomeDaCalendario.scegli(eventi, adesso: adesso)
    }
}

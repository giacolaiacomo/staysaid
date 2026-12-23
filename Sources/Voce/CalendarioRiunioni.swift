import EventKit
import Foundation
import VoceCore

/// Reads the current event's title from the Mac's Calendar, to name a meeting.
/// Only title and times, and only on the Mac.
@MainActor
enum CalendarioRiunioni {
    private static let calendario = EKEventStore()

    static var permesso: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    /// Shows the macOS prompt, the first time.
    @discardableResult
    static func chiedi() async -> Bool {
        (try? await calendario.requestFullAccessToEvents()) ?? false
    }

    /// Today's events not yet started or in progress, in order: only title and start time. Empty without permission.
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

    /// Title of the event a recording started at `adesso` belongs to. Nil without permission or without a certain event.
    static func titolo(adesso: Date) -> String? {
        guard permesso == .fullAccess else { return nil }
        // Half a day back: a long meeting started hours ago is still in progress.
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

import Foundation
import Observation

/// Writes the recaps, one meeting at a time, and never while something else heavy is going on.
@MainActor
@Observable
public final class CoordinatoreRecap {
    /// What the coordinator needs from the rest of the app.
    public struct Agganci: Sendable {
        /// The folder of a meeting, nil if it no longer exists.
        public var cartella: @Sendable (UUID) async -> URL?
        /// The transcript of a meeting, nil if it has none.
        public var testo: @Sendable (UUID) async -> TestoRiunione?
        /// True when no meeting is being recorded or transcribed: only then a recap may start.
        public var libero: @MainActor @Sendable () -> Bool
        /// Called right before the model starts: the place to ask the transcription engines to give memory back.
        public var prepara: @Sendable () async -> Void
        /// Opens the model, ready to answer, and says who it is.
        public var apri: @Sendable () async throws -> (sessione: any SessioneRecap, autore: RecapRiunione.Autore)
        /// Whether the person wants the few sentences on top.
        public var conRiassunto: @MainActor @Sendable () -> Bool

        public init(
            cartella: @escaping @Sendable (UUID) async -> URL?,
            testo: @escaping @Sendable (UUID) async -> TestoRiunione?,
            libero: @escaping @MainActor @Sendable () -> Bool,
            prepara: @escaping @Sendable () async -> Void,
            apri: @escaping @Sendable () async throws -> (sessione: any SessioneRecap, autore: RecapRiunione.Autore),
            conRiassunto: @escaping @MainActor @Sendable () -> Bool
        ) {
            self.cartella = cartella; self.testo = testo; self.libero = libero; self.prepara = prepara; self.apri = apri
            self.conRiassunto = conRiassunto
        }
    }

    /// Meetings waiting or being worked on. A meeting that isn't here is `.fermo`.
    public private(set) var stati: [UUID: StatoRecap] = [:]
    /// Grows every time a recap file is written, changed or removed: views read the file again when it changes.
    public private(set) var giro = 0

    public init(agganci: Agganci, attesa: Duration = .seconds(2)) {}

    public func stato(_ id: UUID) -> StatoRecap { stati[id] ?? .fermo }

    /// Queues the recap of a meeting. Does nothing if it is already queued or running.
    public func chiedi(_ id: UUID) {}

    /// Takes a meeting out of the queue, or stops the work on it and closes the model.
    public func annulla(_ id: UUID) {}

    /// The recap on disk, nil if there is none.
    public func leggi(_ id: UUID) async -> RecapRiunione? { nil }

    /// Removes one point from the recap on disk.
    public func togli(punto: UUID, da id: UUID) async {}

    /// Deletes the recap of a meeting.
    public func cancella(_ id: UUID) async {}

    /// Tells the views a recap may have changed on disk without the coordinator writing it (an assistant saved one).
    public func segnala() { giro += 1 }

    /// Returns when nothing is queued or running any more.
    public func attendi() async {}

    /// Stops everything and closes the model: the app is quitting.
    public func chiudi() async {}
}

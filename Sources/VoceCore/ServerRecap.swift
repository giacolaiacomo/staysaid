import Foundation

/// The language model on this Mac: llama.cpp's server in a process of its own, listening only on this machine behind a random key.
/// It exists for the length of one recap: `chiudi()` ends the process and the memory goes back at once.
public actor ServerRecap: SessioneRecap {
    /// `registro` is a file where the process id is kept while the engine runs, so that a later launch can find one left behind by a crash.
    public init(eseguibile: URL, modello: URL, registro: URL? = nil, contesto: Int = 8192, attesaAvvio: Duration = .seconds(120)) {}

    /// Starts the process and waits until it answers. Throws `motoreAssente`, `modelloAssente` or `nonParte`.
    public func avvia() async throws {}

    public func rispondi(_ domanda: DomandaRecap) async throws -> String { "" }

    public func chiudi() async {}

    /// Ends an engine left running by an earlier launch that crashed, if `registro` names a live process whose program is `eseguibile`.
    public static func spegniRimasto(registro: URL, eseguibile: URL) {}
}

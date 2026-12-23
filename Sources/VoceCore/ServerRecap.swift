import Foundation

/// The language model on this Mac: llama.cpp's server in a process of its own, listening only on this machine behind a random key.
/// It exists for the length of one recap: `chiudi()` ends the process and the memory goes back at once.
public actor ServerRecap: SessioneRecap {
    public init(eseguibile: URL, modello: URL, contesto: Int = 8192, attesaAvvio: Duration = .seconds(120)) {}

    /// Starts the process and waits until it answers. Throws `motoreAssente`, `modelloAssente` or `nonParte`.
    public func avvia() async throws {}

    public func rispondi(_ domanda: DomandaRecap) async throws -> String { "" }

    public func chiudi() async {}
}

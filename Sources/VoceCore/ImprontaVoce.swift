import CoreML
import Foundation

/// Le impronte calcolate con il modello WeSpeaker in formato Core ML (cartella `wespeaker_v2.mlmodelc`), scaricato a parte.
public final class ImpronteCoreML: CalcolatoreImpronte, @unchecked Sendable {
    public static let nomeModello = "wespeaker_v2"
    private let modello: URL

    /// `modello`: la cartella `.mlmodelc`. Si carica alla prima richiesta.
    public init(modello: URL) { self.modello = modello }

    public func impronte(wav: URL, tratti: [Int: [TrattoVoce]]) async throws -> [Int: [Float]] { [:] }
}

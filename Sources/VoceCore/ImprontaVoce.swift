import CoreML
import Foundation

/// Voice prints computed with the WeSpeaker model in Core ML format (folder `wespeaker_v2.mlmodelc`), downloaded separately.
public final class ImpronteCoreML: CalcolatoreImpronte, @unchecked Sendable {
    public static let nomeModello = "wespeaker_v2"
    private let modello: URL
    private let blocco = NSLock()
    /// The loaded model; only touched while holding `blocco`.
    private var rete: MLModel?

    /// The model wants 10 s windows.
    private static let finestra = 10 * LettoreWAV.frequenza
    /// Two minutes of speech are enough to recognize a person.
    private static let massimo = 120 * LettoreWAV.frequenza
    private static let misura = 256

    private enum ErroreImpronta: Error { case uscitaNonValida }

    /// `modello`: the `.mlmodelc` folder. Loaded on first request.
    public init(modello: URL) { self.modello = modello }

    public func impronte(wav: URL, tratti: [Int: [TrattoVoce]]) async throws -> [Int: [Float]] {
        guard !tratti.isEmpty else { return [:] }
        // Reading and computing are slow: never on the caller's actor.
        return try await Task.detached { try self.calcola(wav: wav, tratti: tratti) }.value
    }

    private func calcola(wav: URL, tratti: [Int: [TrattoVoce]]) throws -> [Int: [Float]] {
        // An `MLModel` must be used by one thread at a time: the lock covers loading and computing.
        blocco.lock()
        defer { blocco.unlock() }
        let rete = try carica()
        let lettore = try LettoreWAV(wav)
        var risultato: [Int: [Float]] = [:]
        for (persona, suoi) in tratti {
            let voce = try Self.voce(suoi, da: lettore)
            // Under 10 s the voice print isn't reliable.
            guard voce.count >= Self.finestra else { continue }
            if let impronta = try Self.impronta(voce, con: rete) { risultato[persona] = impronta }
        }
        return risultato
    }

    private func carica() throws -> MLModel {
        if let rete { return rete }
        let configurazione = MLModelConfiguration()
        configurazione.computeUnits = .cpuOnly
        let nuova = try MLModel(contentsOf: modello, configuration: configurazione)
        rete = nuova
        return nuova
    }

    /// The first 120 s of a person's speech, read segment by segment.
    private static func voce(_ tratti: [TrattoVoce], da lettore: LettoreWAV) throws -> [Float] {
        var voce: [Float] = []
        for tratto in tratti.sorted(by: { $0.inizio < $1.inizio }) {
            // Cut in seconds, before converting to samples: an absurd timestamp must not crash the app.
            let inizio = min(max(tratto.inizio, 0), lettore.durata)
            let fine = min(max(tratto.fine, 0), lettore.durata)
            let primo = Int((inizio * Double(LettoreWAV.frequenza)).rounded())
            let ultimo = Int((fine * Double(LettoreWAV.frequenza)).rounded())
            let quanti = min(ultimo - primo, massimo - voce.count)
            if quanti > 0 { voce += try lettore.leggi(da: primo, quanti: quanti) }
            if voce.count >= massimo { break }
        }
        return voce
    }

    /// Mean of the window embeddings, scaled to length 1; `nil` if it's zero.
    private static func impronta(_ voce: [Float], con rete: MLModel) throws -> [Float]? {
        var somma = [Float](repeating: 0, count: misura)
        for da in stride(from: 0, to: voce.count, by: finestra) {
            let pezzo = voce[da..<min(da + finestra, voce.count)]
            // A tail under 5 s is discarded.
            guard pezzo.count >= finestra / 2 else { break }
            let vettore = try autoreleasepool { try embedding(pezzo, con: rete) }
            for i in 0..<misura { somma[i] += vettore[i] }
        }
        // The sum points the same way as the mean: normalized, it gives the same voice print.
        let norma = somma.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norma > 0 else { return nil }
        return somma.map { $0 / norma }
    }

    private static func embedding(_ pezzo: ArraySlice<Float>, con rete: MLModel) throws -> [Float] {
        // The model has three slots: three copies of the same window, and a short tail repeats from the start.
        let onda = try MLMultiArray(shape: [3, NSNumber(value: finestra)], dataType: .float32)
        onda.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in
            for i in p.indices { p[i] = pezzo[pezzo.startIndex + (i % finestra) % pezzo.count] }
        }
        let maschera = try MLMultiArray(shape: [3, 589], dataType: .float32)
        maschera.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in p.update(repeating: 1) }
        let uscita = try rete.prediction(from: MLDictionaryFeatureProvider(dictionary: ["waveform": onda, "mask": maschera]))
        guard let valori = uscita.featureValue(for: "embedding")?.multiArrayValue else { throw ErroreImpronta.uscitaNonValida }
        // With shape [3, 256] the first 256 are the first slot.
        let numeri = MLShapedArray<Float>(converting: valori).scalars
        guard numeri.count >= misura else { throw ErroreImpronta.uscitaNonValida }
        return Array(numeri.prefix(misura))
    }
}

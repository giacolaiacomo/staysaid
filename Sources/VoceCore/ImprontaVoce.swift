import CoreML
import Foundation

/// Le impronte calcolate con il modello WeSpeaker in formato Core ML (cartella `wespeaker_v2.mlmodelc`), scaricato a parte.
public final class ImpronteCoreML: CalcolatoreImpronte, @unchecked Sendable {
    public static let nomeModello = "wespeaker_v2"
    private let modello: URL
    private let blocco = NSLock()
    /// Il modello caricato; si tocca solo con `blocco` preso.
    private var rete: MLModel?

    /// Il modello vuole finestre da 10 s.
    private static let finestra = 10 * LettoreWAV.frequenza
    /// Due minuti di voce bastano a riconoscere una persona.
    private static let massimo = 120 * LettoreWAV.frequenza
    private static let misura = 256

    private enum ErroreImpronta: Error { case uscitaNonValida }

    /// `modello`: la cartella `.mlmodelc`. Si carica alla prima richiesta.
    public init(modello: URL) { self.modello = modello }

    public func impronte(wav: URL, tratti: [Int: [TrattoVoce]]) async throws -> [Int: [Float]] {
        guard !tratti.isEmpty else { return [:] }
        // Lettura e calcolo sono lenti: mai sull'attore di chi chiama.
        return try await Task.detached { try self.calcola(wav: wav, tratti: tratti) }.value
    }

    private func calcola(wav: URL, tratti: [Int: [TrattoVoce]]) throws -> [Int: [Float]] {
        // Un `MLModel` va usato da un filo per volta: il blocco copre caricamento e calcolo.
        blocco.lock()
        defer { blocco.unlock() }
        let rete = try carica()
        let lettore = try LettoreWAV(wav)
        var risultato: [Int: [Float]] = [:]
        for (persona, suoi) in tratti {
            let voce = try Self.voce(suoi, da: lettore)
            // Sotto i 10 s l'impronta non è affidabile.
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

    /// I primi 120 s di voce di una persona, letti tratto per tratto.
    private static func voce(_ tratti: [TrattoVoce], da lettore: LettoreWAV) throws -> [Float] {
        var voce: [Float] = []
        for tratto in tratti.sorted(by: { $0.inizio < $1.inizio }) {
            // Si taglia in secondi, prima di passare ai campioni: un istante assurdo non deve far cadere l'app.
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

    /// Media degli embedding delle finestre, portata a lunghezza 1; `nil` se è nulla.
    private static func impronta(_ voce: [Float], con rete: MLModel) throws -> [Float]? {
        var somma = [Float](repeating: 0, count: misura)
        for da in stride(from: 0, to: voce.count, by: finestra) {
            let pezzo = voce[da..<min(da + finestra, voce.count)]
            // Una coda sotto i 5 s si scarta.
            guard pezzo.count >= finestra / 2 else { break }
            let vettore = try autoreleasepool { try embedding(pezzo, con: rete) }
            for i in 0..<misura { somma[i] += vettore[i] }
        }
        // La somma ha la stessa direzione della media: normalizzata dà la stessa impronta.
        let norma = somma.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norma > 0 else { return nil }
        return somma.map { $0 / norma }
    }

    private static func embedding(_ pezzo: ArraySlice<Float>, con rete: MLModel) throws -> [Float] {
        // Il modello ha tre posti: tre copie della stessa finestra, e una coda corta si ripete dall'inizio.
        let onda = try MLMultiArray(shape: [3, NSNumber(value: finestra)], dataType: .float32)
        onda.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in
            for i in p.indices { p[i] = pezzo[pezzo.startIndex + (i % finestra) % pezzo.count] }
        }
        let maschera = try MLMultiArray(shape: [3, 589], dataType: .float32)
        maschera.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in p.update(repeating: 1) }
        let uscita = try rete.prediction(from: MLDictionaryFeatureProvider(dictionary: ["waveform": onda, "mask": maschera]))
        guard let valori = uscita.featureValue(for: "embedding")?.multiArrayValue else { throw ErroreImpronta.uscitaNonValida }
        // Con forma [3, 256] i primi 256 sono il primo posto.
        let numeri = MLShapedArray<Float>(converting: valori).scalars
        guard numeri.count >= misura else { throw ErroreImpronta.uscitaNonValida }
        return Array(numeri.prefix(misura))
    }
}

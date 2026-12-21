import Foundation

/// Legge a tratti un WAV PCM 16 bit mono senza caricarlo intero.
/// La lunghezza vera è quella del file: se l'app è morta mentre registrava, quella in testa è sbagliata.
public struct LettoreWAV: Sendable {
    public static let frequenza = 16000

    public let url: URL
    /// Campioni presenti davvero nel file.
    public let campioni: Int
    private let inizioDati: UInt64

    public init(_ url: URL) throws {
        self.url = url
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let dimensione = try file.seekToEnd()
        try file.seek(toOffset: 0)

        func leggi(_ n: Int) throws -> Data {
            guard let d = try file.read(upToCount: n), d.count == n else { throw ErroreAudio.illeggibile }
            return d
        }
        func u32(_ d: Data, _ i: Int) -> UInt32 {
            d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
        }
        func u16(_ d: Data, _ i: Int) -> UInt16 {
            d.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt16.self)) }
        }

        let testa = try leggi(12)
        guard ["RIFF", "RF64"].contains(String(decoding: testa[0..<4], as: UTF8.self)),
              String(decoding: testa[8..<12], as: UTF8.self) == "WAVE" else { throw ErroreAudio.illeggibile }

        var posizione: UInt64 = 12
        var inizio: UInt64?
        // I blocchi prima di `data` (fmt, LIST, ...) si saltano con la loro misura.
        for _ in 0..<64 {
            guard posizione + 8 <= dimensione else { break }
            try file.seek(toOffset: posizione)
            let intestazione = try leggi(8)
            let nome = String(decoding: intestazione[0..<4], as: UTF8.self)
            let misura = UInt64(u32(intestazione, 4))
            if nome == "data" { inizio = posizione + 8; break }
            if nome == "fmt " {
                guard misura >= 16 else { throw ErroreAudio.illeggibile }
                let fmt = try leggi(16)
                // Un solo canale a 16 bit: altro non lo sappiamo leggere.
                guard u16(fmt, 2) == 1, u16(fmt, 14) == 16 else { throw ErroreAudio.illeggibile }
            }
            posizione += 8 + misura + (misura & 1)
        }
        guard let inizio, inizio <= dimensione else { throw ErroreAudio.illeggibile }
        inizioDati = inizio
        campioni = Int((dimensione - inizio) / 2)
    }

    public var durata: TimeInterval { Double(campioni) / Double(Self.frequenza) }

    /// Fino a `quanti` campioni a partire da `inizio`; meno (o nessuno) se il file finisce prima.
    public func leggi(da inizio: Int, quanti: Int) throws -> [Float] {
        let da = max(0, min(inizio, campioni))
        let n = max(0, min(quanti, campioni - da))
        guard n > 0 else { return [] }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: inizioDati + UInt64(da) * 2)
        var byte = Data()
        byte.reserveCapacity(n * 2)
        while byte.count < n * 2 {
            guard let d = try file.read(upToCount: n * 2 - byte.count), !d.isEmpty else { break }
            byte.append(d)
        }
        return byte.withUnsafeBytes { b in
            (0..<(b.count / 2)).map { Float(Int16(littleEndian: b.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 }
        }
    }

    public func leggiTutto() throws -> [Float] { try leggi(da: 0, quanti: campioni) }
}

/// Dove tagliare un blocco lungo: nel punto più silenzioso.
public enum TaglioBlocchi {
    /// Indice (in `coda`) del centro della finestra con meno energia; a parità vince la prima.
    /// `finestra` predefinita: 0,2 s a 16 kHz.
    public static func punto(in coda: [Float], finestra: Int = 3200) -> Int {
        guard finestra > 0, coda.count > finestra else { return coda.count / 2 }
        // Somme cumulate dei quadrati: l'energia di ogni finestra è una sottrazione.
        var somme = [Double](repeating: 0, count: coda.count + 1)
        for i in 0..<coda.count { somme[i + 1] = somme[i] + Double(coda[i]) * Double(coda[i]) }
        var migliore = 0
        var minima = Double.infinity
        for i in 0...(coda.count - finestra) {
            let energia = somme[i + finestra] - somme[i]
            if energia < minima { minima = energia; migliore = i }
        }
        return migliore + finestra / 2
    }
}

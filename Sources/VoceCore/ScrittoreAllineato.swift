import Foundation

/// Scrive una traccia tenendola allineata all'orologio: dove mancano campioni mette silenzio,
/// dove ce ne sono troppi li scarta. Da usare da una sola coda.
final class ScrittoreAllineato {
    /// Scarto ammesso prima di correggere: sotto, e' solo irregolarita' delle consegne.
    static let tolleranza: TimeInterval = 0.1

    private let scrittore: ScrittoreWAV
    private let origine: OrigineTempo

    var durata: TimeInterval { scrittore.durata }

    init(url: URL, origine: OrigineTempo) throws {
        scrittore = try ScrittoreWAV(url: url)
        self.origine = origine
    }

    /// `host` e' l'istante del primo campione.
    func scrivi(_ campioni: UnsafeBufferPointer<Int16>, host: UInt64) throws {
        let atteso = Self.campioni(origine.secondi(a: host))
        let scarto = atteso - scrittore.campioniScritti
        let margine = Self.campioni(Self.tolleranza)
        if scarto > margine {
            try silenzio(scarto)
        } else if scarto < -margine {
            guard -scarto < campioni.count else { return }
            return try scrittore.scrivi(UnsafeBufferPointer(rebasing: campioni[(-scarto)...]))
        }
        try scrittore.scrivi(campioni)
    }

    func chiudi(a host: UInt64) throws {
        let manca = Self.campioni(origine.secondi(a: host)) - scrittore.campioniScritti
        var errore: (any Error)?
        if manca > 0 { do { try silenzio(manca) } catch let e { errore = e } }
        try scrittore.chiudi()
        if let errore { throw errore }
    }

    private func silenzio(_ quanti: Int) throws {
        let blocco = [Int16](repeating: 0, count: 16_000)
        var restano = quanti
        while restano > 0 {
            let n = min(restano, blocco.count)
            try blocco.withUnsafeBufferPointer { try scrittore.scrivi(UnsafeBufferPointer(rebasing: $0[..<n])) }
            restano -= n
        }
    }

    private static func campioni(_ secondi: TimeInterval) -> Int { Int((secondi * Double(ScrittoreWAV.frequenza)).rounded()) }
}

extension ScrittoreWAV {
    /// Rimette le lunghezze giuste a un file rimasto aperto quando l'app e' morta. Restituisce la durata.
    static func ripara(_ url: URL) throws -> TimeInterval {
        let h = try FileHandle(forUpdating: url)
        defer { try? h.close() }
        let fine = Int(try h.seekToEnd())
        let byteDati = max(0, fine - byteIntestazione) / 2 * 2
        try h.seek(toOffset: 0)
        try h.write(contentsOf: intestazione(byteDati: UInt32(clamping: byteDati)))
        return Double(byteDati / 2) / Double(frequenza)
    }
}

import Foundation

/// A piece of a meeting's audio in its own file: the evidence for a quote.
public enum SpezzoneRiunione {
    /// A margin before and after, so the sentence doesn't start or end cut off.
    public static let margine: TimeInterval = 0.3

    /// Writes to `uscita` (m4a) the audio of `sorgente` between `inizio` and `fine`, in seconds.
    /// `sorgente` is a 16 kHz mono WAV or an m4a; it is left untouched.
    public static func scrivi(da sorgente: URL, inizio: TimeInterval, fine: TimeInterval, in uscita: URL) async throws {
        let fm = FileManager.default
        let lavoro = fm.temporaryDirectory.appendingPathComponent("staysaid-spezzone-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: lavoro, withIntermediateDirectories: true)
        // Meeting audio doesn't stay lying around: work files are removed however it goes.
        defer { try? fm.removeItem(at: lavoro) }
        var wav = sorgente
        if sorgente.pathExtension.lowercased() != "wav" {
            wav = lavoro.appendingPathComponent("intero.wav")
            try await AudioCompresso.espandi(sorgente, in: wav)
        }
        let taglio = lavoro.appendingPathComponent("taglio.wav")
        try taglia(wav, inizio: inizio, fine: fine, in: taglio)
        if fm.fileExists(atPath: uscita.path) { try fm.removeItem(at: uscita) }
        try await AudioCompresso.comprimi(taglio, in: uscita)
    }

    /// Copies to `uscita` the samples between `inizio` and `fine`, with the margin, without loading the whole file.
    static func taglia(_ wav: URL, inizio: TimeInterval, fine: TimeInterval, in uscita: URL) throws {
        let lettore = try LettoreWAV(wav)
        let frequenza = Double(LettoreWAV.frequenza)
        let da = max(0, Int((inizio - margine) * frequenza))
        let a = min(lettore.campioni, Int((fine + margine) * frequenza))
        guard a > da else { throw ErroreAudio.illeggibile }
        let scrittore = try ScrittoreWAV(url: uscita)
        var punto = da
        while punto < a {
            let pezzo = try lettore.leggi(da: punto, quanti: min(160_000, a - punto))
            guard !pezzo.isEmpty else { break }
            try scrittore.scrivi(pezzo.map { Int16(max(-32768, min(32767, ($0 * 32768).rounded()))) })
            punto += pezzo.count
        }
        try scrittore.chiudi()
    }
}

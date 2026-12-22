import Foundation

/// Un pezzo dell'audio di una riunione in un file a se': la prova di una citazione.
public enum SpezzoneRiunione {
    /// Un margine prima e dopo, perche' la frase non parta ne' finisca tagliata.
    public static let margine: TimeInterval = 0.3

    /// Scrive in `uscita` (m4a) l'audio di `sorgente` tra `inizio` e `fine`, in secondi.
    /// `sorgente` e' un WAV 16 kHz mono oppure un m4a; non viene toccata.
    public static func scrivi(da sorgente: URL, inizio: TimeInterval, fine: TimeInterval, in uscita: URL) async throws {
        let fm = FileManager.default
        let lavoro = fm.temporaryDirectory.appendingPathComponent("vocely-spezzone-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: lavoro, withIntermediateDirectories: true)
        // L'audio della riunione non resta in giro: i file di lavoro si tolgono comunque vada.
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

    /// Copia in `uscita` i campioni tra `inizio` e `fine`, con il margine, senza caricare il file intero.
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

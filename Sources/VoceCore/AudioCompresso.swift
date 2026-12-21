import AVFoundation
import Foundation
import os

/// WAV 16 kHz mono 16 bit ↔ m4a AAC.
public enum AudioCompresso {
    /// Scrive `m4a` e controlla che si rilegga con la stessa durata. Non tocca il WAV. Se fallisce non lascia `m4a`.
    public static func comprimi(_ wav: URL, in m4a: URL) async throws {
        try await inDisparte { annullamento in try comprimiOra(wav, in: m4a, annullamento: annullamento) }
    }

    public static func espandi(_ m4a: URL, in wav: URL) async throws {
        try await inDisparte { annullamento in try espandiOra(m4a, in: wav, annullamento: annullamento) }
    }

    /// Durata di un m4a letta dall'intestazione; nil se non si apre.
    static func durata(m4a: URL) -> TimeInterval? {
        autoreleasepool { () -> TimeInterval? in
            guard let file = try? AVAudioFile(forReading: m4a), file.fileFormat.sampleRate > 0 else { return nil }
            return Double(file.length) / file.fileFormat.sampleRate
        }
    }

    static let frequenza = Double(ScrittoreWAV.frequenza)
    static let bitrate = 48_000
    /// Campioni in memoria alla volta (circa 4 s): la memoria non cresce con la durata.
    static let campioniPerTratto: AVAudioFrameCount = 65_536
    static let scartoDurata: TimeInterval = 0.2
    /// Sotto questo picco l'originale conta come muto (circa -54 dBFS): l'AAC puo' azzerare un fruscio cosi' basso.
    static let piccoMuto: UInt16 = 64

    // MARK: - Lavoro fuori dal pool

    /// Il lavoro e' bloccante: gira su una coda sua, non sul main ne' sui thread della concorrenza.
    private static let coda = DispatchQueue(label: "voce.audio-compresso", qos: .utility, attributes: .concurrent)

    private static func inDisparte(_ lavoro: @escaping @Sendable (Annullamento) throws -> Void) async throws {
        try Task.checkCancellation()
        let annullamento = Annullamento()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuazione: CheckedContinuation<Void, any Error>) in
                coda.async {
                    do {
                        try lavoro(annullamento)
                        continuazione.resume()
                    } catch {
                        continuazione.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            annullamento.annulla()
        }
    }

    // MARK: - Compressione

    private static func comprimiOra(_ wav: URL, in m4a: URL, annullamento: Annullamento) throws {
        try annullamento.controlla()
        let sorgente = try LettoreWAVCompresso.apri(wav)
        defer { sorgente.chiudi() }
        guard sorgente.campioni > 0 else { throw ErroreAudio.illeggibile }

        let provvisorio = accanto(m4a, estensione: "m4a")
        do {
            let piccoOriginale = try scriviAAC(da: sorgente, in: provvisorio, annullamento: annullamento)
            try annullamento.controlla()
            let letto: Decodificato
            do {
                letto = try decodifica(provvisorio, annullamento: annullamento)
            } catch let e as CancellationError {
                throw e
            } catch {
                throw ErroreAudio.conversioneNonRiuscita
            }
            let attesa = Double(sorgente.campioni) / frequenza
            guard abs(letto.durata - attesa) <= scartoDurata else { throw ErroreAudio.conversioneNonRiuscita }
            if piccoOriginale >= piccoMuto, letto.picco == 0 { throw ErroreAudio.conversioneNonRiuscita }
            try consolida(provvisorio, in: m4a)
        } catch {
            try? FileManager.default.removeItem(at: provvisorio)
            throw mappa(error)
        }
    }

    /// Restituisce il picco dell'originale.
    private static func scriviAAC(da sorgente: LettoreWAVCompresso, in url: URL, annullamento: Annullamento) throws -> UInt16 {
        let impostazioni: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: frequenza,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitrate,
        ]
        return try autoreleasepool {
            let file: AVAudioFile
            do {
                file = try AVAudioFile(forWriting: url, settings: impostazioni, commonFormat: .pcmFormatInt16, interleaved: true)
            } catch {
                throw ErroreAudio.conversioneNonRiuscita
            }
            // Chiuso qui: la rilettura deve vedere il file completo, con le informazioni sul ritardo di codifica.
            defer { file.close() }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: campioniPerTratto) else {
                throw ErroreAudio.conversioneNonRiuscita
            }
            var picco: UInt16 = 0
            while true {
                try annullamento.controlla()
                let n = try autoreleasepool { try sorgente.leggi(in: buffer, picco: &picco) }
                if n == 0 { break }
                do { try file.write(from: buffer) } catch { throw ErroreAudio.conversioneNonRiuscita }
            }
            return picco
        }
    }

    // MARK: - Espansione

    private static func espandiOra(_ m4a: URL, in wav: URL, annullamento: Annullamento) throws {
        try annullamento.controlla()
        let provvisorio = accanto(wav, estensione: "wav")
        do {
            let scrittore = try ScrittoreWAV(url: provvisorio)
            let letto = try decodifica(m4a, annullamento: annullamento) { buffer in
                guard let p = buffer.int16ChannelData?[0] else { throw ErroreAudio.conversioneNonRiuscita }
                try scrittore.scrivi(UnsafeBufferPointer(start: p, count: Int(buffer.frameLength)))
            }
            try scrittore.chiudi()
            guard letto.campioni > 0 else { throw ErroreAudio.illeggibile }
            guard abs(letto.durata - letto.dichiarata) <= scartoDurata,
                  abs(scrittore.durata - letto.durata) <= scartoDurata else { throw ErroreAudio.conversioneNonRiuscita }
            try consolida(provvisorio, in: wav)
        } catch {
            try? FileManager.default.removeItem(at: provvisorio)
            throw mappa(error)
        }
    }

    // MARK: - Decodifica

    private struct Decodificato {
        var campioni = 0
        var picco: UInt16 = 0
        /// Durata scritta nel contenitore, ritardo di codifica escluso.
        var dichiarata: TimeInterval = 0
        var durata: TimeInterval { Double(campioni) / AudioCompresso.frequenza }
    }

    /// Decodifica tutto il file a tratti. AVAudioFile (ExtAudioFile) toglie da solo i campioni di innesco
    /// dell'AAC grazie alle informazioni che scrive alla chiusura: il primo campione letto e' il primo dell'originale.
    private static func decodifica(
        _ url: URL,
        annullamento: Annullamento,
        ogniTratto: (AVAudioPCMBuffer) throws -> Void = { _ in }
    ) throws -> Decodificato {
        try autoreleasepool {
            let file: AVAudioFile
            do {
                file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
            } catch {
                throw ErroreAudio.illeggibile
            }
            let formato = file.processingFormat
            guard formato.channelCount == 1, formato.sampleRate == frequenza else { throw ErroreAudio.conversioneNonRiuscita }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: campioniPerTratto) else {
                throw ErroreAudio.conversioneNonRiuscita
            }
            var esito = Decodificato()
            esito.dichiarata = Double(file.length) / frequenza
            while file.framePosition < file.length {
                try annullamento.controlla()
                let n: Int = try autoreleasepool {
                    do { try file.read(into: buffer) } catch { throw ErroreAudio.illeggibile }
                    let n = Int(buffer.frameLength)
                    guard n > 0, let p = buffer.int16ChannelData?[0] else { return 0 }
                    for i in 0..<n { esito.picco = max(esito.picco, p[i].magnitude) }
                    try ogniTratto(buffer)
                    return n
                }
                if n == 0 { break }
                esito.campioni += n
            }
            return esito
        }
    }

    // MARK: - File

    /// File nascosto nella stessa cartella della destinazione, cosi' la rinomina finale e' atomica.
    private static func accanto(_ destinazione: URL, estensione: String) -> URL {
        let base = destinazione.deletingPathExtension().lastPathComponent
        return destinazione.deletingLastPathComponent()
            .appendingPathComponent(".\(base)-\(UUID().uuidString).parziale.\(estensione)")
    }

    /// Porta su disco il provvisorio e lo mette al posto della destinazione in un colpo solo.
    private static func consolida(_ provvisorio: URL, in destinazione: URL) throws {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: provvisorio.path)
            let h = try FileHandle(forUpdating: provvisorio)
            defer { try? h.close() }
            try h.synchronize()
        } catch {
            throw ErroreAudio.conversioneNonRiuscita
        }
        guard rename(provvisorio.path, destinazione.path) == 0 else { throw ErroreAudio.conversioneNonRiuscita }
    }

    private static func mappa(_ errore: any Error) -> any Error {
        if errore is ErroreAudio || errore is CancellationError { return errore }
        return ErroreAudio.conversioneNonRiuscita
    }
}

// MARK: - Annullamento

private final class Annullamento: Sendable {
    private let annullato = OSAllocatedUnfairLock(initialState: false)
    func annulla() { annullato.withLock { $0 = true } }
    func controlla() throws {
        if annullato.withLock({ $0 }) { throw CancellationError() }
    }
}

// MARK: - Lettura del WAV a tratti

/// Legge i campioni di un WAV 16 kHz mono 16 bit. La lunghezza e' quella del file, non quella in testa,
/// che resta a zero se l'app e' morta mentre registrava.
private final class LettoreWAVCompresso {
    private let handle: FileHandle
    let campioni: Int
    private var letti = 0

    private init(handle: FileHandle, campioni: Int) {
        self.handle = handle
        self.campioni = campioni
    }

    static func apri(_ url: URL) throws -> LettoreWAVCompresso {
        guard let h = try? FileHandle(forReadingFrom: url) else { throw ErroreAudio.illeggibile }
        do {
            let fine = try h.seekToEnd()
            let inizioDati = try cercaDati(h, fine: fine)
            try h.seek(toOffset: inizioDati)
            return LettoreWAVCompresso(handle: h, campioni: Int((fine - inizioDati) / 2))
        } catch {
            try? h.close()
            throw ErroreAudio.illeggibile
        }
    }

    func chiudi() { try? handle.close() }

    /// Riempie `buffer` con il tratto successivo e aggiorna `picco`. 0 alla fine.
    func leggi(in buffer: AVAudioPCMBuffer, picco: inout UInt16) throws -> Int {
        let quanti = min(Int(buffer.frameCapacity), campioni - letti)
        guard quanti > 0, let destinazione = buffer.int16ChannelData?[0] else {
            buffer.frameLength = 0
            return 0
        }
        guard let dati = try? handle.read(upToCount: quanti * 2), dati.count == quanti * 2 else {
            throw ErroreAudio.illeggibile
        }
        dati.withUnsafeBytes { grezzi in
            // Mac Intel e Apple Silicon sono little endian come il WAV.
            for i in 0..<quanti {
                let c = grezzi.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                destinazione[i] = c
                picco = max(picco, c.magnitude)
            }
        }
        buffer.frameLength = AVAudioFrameCount(quanti)
        letti += quanti
        return quanti
    }

    /// Controlla il formato e restituisce dove cominciano i campioni.
    private static func cercaDati(_ h: FileHandle, fine: UInt64) throws -> UInt64 {
        try h.seek(toOffset: 0)
        let testa = try leggiEsatti(h, 12)
        guard testa.prefix(4) == Data("RIFF".utf8), testa.dropFirst(8).prefix(4) == Data("WAVE".utf8) else {
            throw ErroreAudio.illeggibile
        }
        var posizione: UInt64 = 12
        var formatoBuono = false
        for _ in 0..<64 {
            guard posizione + 8 <= fine else { break }
            try h.seek(toOffset: posizione)
            let blocco = try leggiEsatti(h, 8)
            let id = blocco.prefix(4)
            let taglia = UInt64(le32(blocco, 4))
            if id == Data("data".utf8) {
                guard formatoBuono else { throw ErroreAudio.illeggibile }
                return posizione + 8
            }
            if id == Data("fmt ".utf8) {
                guard taglia >= 16 else { throw ErroreAudio.illeggibile }
                let fmt = try leggiEsatti(h, 16)
                guard le16(fmt, 0) == 1,              // PCM
                      le16(fmt, 2) == 1,              // mono
                      le32(fmt, 4) == UInt32(ScrittoreWAV.frequenza),
                      le16(fmt, 14) == 16 else { throw ErroreAudio.illeggibile }
                formatoBuono = true
            }
            posizione += 8 + taglia + (taglia & 1)
        }
        throw ErroreAudio.illeggibile
    }

    private static func leggiEsatti(_ h: FileHandle, _ n: Int) throws -> Data {
        guard let d = try h.read(upToCount: n), d.count == n else { throw ErroreAudio.illeggibile }
        return Data(d)
    }

    private static func le16(_ d: Data, _ i: Int) -> UInt16 {
        let b = d.startIndex + i
        return UInt16(d[b]) | UInt16(d[b + 1]) << 8
    }

    private static func le32(_ d: Data, _ i: Int) -> UInt32 {
        let b = d.startIndex + i
        return UInt32(d[b]) | UInt32(d[b + 1]) << 8 | UInt32(d[b + 2]) << 16 | UInt32(d[b + 3]) << 24
    }
}

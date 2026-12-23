import AVFoundation
import Foundation
import UniformTypeIdentifiers

public enum ErroreImportazione: Error, Equatable, Sendable {
    case nessunAudio
    /// More files than can be assigned to the two tracks.
    case troppiFile
    /// Name of the file that doesn't open as audio.
    case illeggibile(String)
    /// Name of the file with no samples.
    case vuoto(String)

    public var messaggio: String {
        switch self {
        case .nessunAudio: "Nella scelta non c'è nessun file audio"
        case .troppiFile: "Scegli un file solo, oppure i due file della stessa riunione (microfono e audio degli altri)"
        case .illeggibile(let nome): "Non riesco a leggere l'audio di «\(nome)»"
        case .vuoto(let nome): "«\(nome)» non contiene audio"
        }
    }
}

/// Brings a meeting recorded elsewhere into the store, as if Staysaid had recorded it.
public enum ImportaRiunione {
    /// What the file chooser offers.
    public static let tipiAccettati: [UTType] = [.audio, .mpeg4Movie, .quickTimeMovie, .folder]

    /// The tracks to import. A single file is the whole meeting: it goes into the others' track,
    /// which tells people apart, and nobody shows up as «Tu».
    public struct Tracce: Equatable, Sendable {
        public let microfono: URL?
        public let sistema: URL
        public init(microfono: URL?, sistema: URL) { self.microfono = microfono; self.sistema = sistema }
    }

    public enum Scelta: Equatable, Sendable {
        case pronta(Tracce)
        /// Two files with no name saying which one is the mic: the person chooses.
        case daChiedere(URL, URL)
    }

    /// From the chosen files and folders to tracks. A folder stands for the audio files it contains (or its videos,
    /// if it has no audio), without subfolders.
    /// The name decides the track: «mic», «microfono», «microphone» for the mic; «system», «sistema» for the others.
    public static func scegli(_ selezione: [URL]) throws -> Scelta {
        let audio = fileAudio(in: selezione)
        guard let primo = audio.first else { throw ErroreImportazione.nessunAudio }
        if audio.count == 1 { return .pronta(Tracce(microfono: nil, sistema: primo)) }

        let microfoni = audio.filter { traccia(dalNome: $0) == .microfono }
        let sistemi = audio.filter { traccia(dalNome: $0) == .sistema }
        if microfoni.count == 1, sistemi.count == 1 {
            return .pronta(Tracce(microfono: microfoni[0], sistema: sistemi[0]))
        }
        guard audio.count == 2 else { throw ErroreImportazione.troppiFile }
        if microfoni.count == 1, let altro = audio.first(where: { $0 != microfoni[0] }) {
            return .pronta(Tracce(microfono: microfoni[0], sistema: altro))
        }
        if sistemi.count == 1, let altro = audio.first(where: { $0 != sistemi[0] }) {
            return .pronta(Tracce(microfono: altro, sistema: sistemi[0]))
        }
        return .daChiedere(audio[0], audio[1])
    }

    /// Converts the tracks into the store and closes the meeting, ready to transcribe.
    /// If something fails the store stays as it was; the originals are never touched.
    public static func importa(_ tracce: Tracce, in archivio: ArchivioRiunioni) async throws -> Riunione {
        var coppie: [(Traccia, URL)] = [(.sistema, tracce.sistema)]
        if let microfono = tracce.microfono { coppie.append((.microfono, microfono)) }

        // First check that everything opens: a bad file must not leave an empty meeting.
        var durataStimata: TimeInterval = 0
        for (_, url) in coppie {
            let d = try await durata(di: url)
            durataStimata = max(durataStimata, d)
        }
        let inizio = inizio(di: coppie.map(\.1), durata: durataStimata)

        let riunione = try await archivio.crea(app: nil, inizio: inizio, importata: true)
        do {
            var durata: TimeInterval = 0
            for (traccia, url) in coppie {
                let destinazione = await archivio.file(per: riunione.id, traccia: traccia)
                let d = try await Task.detached(priority: .utility) { try converti(url, in: destinazione) }.value
                // Like recorded tracks: readable only by the user.
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinazione.path)
                durata = max(durata, d)
            }
            try await archivio.chiudi(riunione.id, durata: durata)
            guard let chiusa = await archivio.riunioni().first(where: { $0.id == riunione.id }) else {
                throw ErroreArchivioRiunioni.riunioneSconosciuta
            }
            return chiusa
        } catch {
            await archivio.rimuovi(riunione.id)
            throw error
        }
    }

    // MARK: - File selection

    static func fileAudio(in selezione: [URL]) -> [URL] {
        var visti = Set<String>()
        var esito: [URL] = []
        for url in selezione {
            let candidati: [URL]
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let dentro = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                                                          options: [.skipsHiddenFiles])) ?? []
                let file = dentro.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                    .map { $0.resolvingSymlinksInPath() }.filter(eAudio)
                // A recorder may save the same meeting as audio and as video: a folder's videos count only if it has no audio.
                let senzaVideo = file.filter { !eVideo($0) }
                candidati = senzaVideo.isEmpty ? file : senzaVideo
            } else {
                candidati = [url]
            }
            // Real path: the same folder seen through a link counts once.
            for c in candidati.map({ $0.resolvingSymlinksInPath() }) where eAudio(c) && visti.insert(c.path).inserted {
                esito.append(c)
            }
        }
        return esito
    }

    private static func eAudio(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let tipo = UTType(filenameExtension: url.pathExtension) else { return false }
        return tipo.conforms(to: .audio) || eVideo(tipo)
    }

    /// M4A also conforms to the MPEG-4 movie type: audio types stay on the audio path.
    private static func eVideo(_ tipo: UTType) -> Bool {
        !tipo.conforms(to: .audio) && (tipo.conforms(to: .mpeg4Movie) || tipo.conforms(to: .quickTimeMovie))
    }

    private static func eVideo(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension).map { eVideo($0) } ?? false
    }

    /// From the whole words of the name, without extension. Nil if the name doesn't say.
    static func traccia(dalNome url: URL) -> Traccia? {
        let parole = Set(url.deletingPathExtension().lastPathComponent.lowercased()
            .split(whereSeparator: { !$0.isLetter }).map(String.init))
        let microfono = !parole.isDisjoint(with: ["mic", "microfono", "microphone"])
        let sistema = !parole.isDisjoint(with: ["system", "sistema"])
        if microfono == sistema { return nil }
        return microfono ? .microfono : .sistema
    }

    // MARK: - Times

    private static func durata(di url: URL) async throws -> TimeInterval {
        if eVideo(url) { return try await durataVideo(di: url) }
        return try autoreleasepool {
            guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else {
                throw ErroreImportazione.illeggibile(url.lastPathComponent)
            }
            guard file.length > 0 else { throw ErroreImportazione.vuoto(url.lastPathComponent) }
            return Double(file.length) / file.fileFormat.sampleRate
        }
    }

    private static func durataVideo(di url: URL) async throws -> TimeInterval {
        let nome = url.lastPathComponent
        let asset = AVURLAsset(url: url)
        let secondi: TimeInterval
        let senzaAudio: Bool
        do {
            senzaAudio = try await asset.loadTracks(withMediaType: .audio).isEmpty
            secondi = try await asset.load(.duration).seconds
        } catch {
            throw ErroreImportazione.illeggibile(nome)
        }
        guard !senzaAudio, secondi > 0 else { throw ErroreImportazione.vuoto(nome) }
        return secondi
    }

    /// The file is created when recording starts and last modified when it ends.
    /// A copy has the copy's creation date, which is later: then modification minus duration wins.
    static func inizio(di file: [URL], durata: TimeInterval) -> Date {
        var date: [Date] = []
        for url in file {
            guard let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else { continue }
            if let c = v.creationDate { date.append(c) }
            if let m = v.contentModificationDate { date.append(m.addingTimeInterval(-durata)) }
        }
        return date.min() ?? Date().addingTimeInterval(-durata)
    }

    // MARK: - Conversion

    /// Any audio macOS can read, or the sound of a video → 16 kHz mono 16-bit WAV. Channels are mixed, none is lost.
    /// Returns the written duration. Blocking work: call it off the main thread.
    static func converti(_ sorgente: URL, in wav: URL) throws -> TimeInterval {
        if eVideo(sorgente) { return try convertiVideo(sorgente, in: wav) }
        let nome = sorgente.lastPathComponent
        return try autoreleasepool {
            guard let file = try? AVAudioFile(forReading: sorgente) else { throw ErroreImportazione.illeggibile(nome) }
            let ingresso = file.processingFormat
            guard let uscita = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(ScrittoreWAV.frequenza),
                                             channels: 1, interleaved: true),
                  let convertitore = AVAudioConverter(from: ingresso, to: uscita),
                  let lettura = Lettura(file: file) else { throw ErroreImportazione.illeggibile(nome) }
            convertitore.downmix = true
            let capacita = AVAudioFrameCount((Double(Lettura.campioniPerTratto) * uscita.sampleRate / ingresso.sampleRate).rounded(.up)) + 1_024
            guard let buffer = AVAudioPCMBuffer(pcmFormat: uscita, frameCapacity: capacita) else {
                throw ErroreImportazione.illeggibile(nome)
            }

            let scrittore = try ScrittoreWAV(url: wav)
            while true {
                var errore: NSError?
                let stato = convertitore.convert(to: buffer, error: &errore) { quanti, statoIngresso in
                    lettura.prossimo(quanti, stato: statoIngresso)
                }
                if stato == .error || lettura.fallita { throw ErroreImportazione.illeggibile(nome) }
                if buffer.frameLength > 0, let p = buffer.int16ChannelData?[0] {
                    try scrittore.scrivi(UnsafeBufferPointer(start: p, count: Int(buffer.frameLength)))
                }
                if stato == .endOfStream || (stato == .inputRanDry && lettura.finita) { break }
            }
            try scrittore.chiudi()
            guard scrittore.campioniScritti > 0 else { throw ErroreImportazione.vuoto(nome) }
            return scrittore.durata
        }
    }

    /// All the audio tracks of a video, mixed into one. Read one sample buffer at a time.
    private static func convertiVideo(_ sorgente: URL, in wav: URL) throws -> TimeInterval {
        let nome = sorgente.lastPathComponent
        let asset = AVURLAsset(url: sorgente)
        guard let tracce = tracceAudio(di: asset), let lettore = try? AVAssetReader(asset: asset) else {
            throw ErroreImportazione.illeggibile(nome)
        }
        guard !tracce.isEmpty else { throw ErroreImportazione.vuoto(nome) }

        let impostazioni: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: ScrittoreWAV.frequenza,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let uscita = AVAssetReaderAudioMixOutput(audioTracks: tracce, audioSettings: impostazioni)
        guard lettore.canAdd(uscita) else { throw ErroreImportazione.illeggibile(nome) }
        lettore.add(uscita)
        guard lettore.startReading() else { throw ErroreImportazione.illeggibile(nome) }

        let scrittore = try ScrittoreWAV(url: wav)
        var altri = true
        while altri {
            altri = try autoreleasepool {
                guard let campione = uscita.copyNextSampleBuffer() else { return false }
                guard let blocco = CMSampleBufferGetDataBuffer(campione) else { return true }
                var campioni = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(blocco) / MemoryLayout<Int16>.size)
                guard !campioni.isEmpty else { return true }
                let stato = campioni.withUnsafeMutableBytes { byte in
                    CMBlockBufferCopyDataBytes(blocco, atOffset: 0, dataLength: byte.count, destination: byte.baseAddress!)
                }
                guard stato == kCMBlockBufferNoErr else { throw ErroreImportazione.illeggibile(nome) }
                try campioni.withUnsafeBufferPointer { try scrittore.scrivi($0) }
                return true
            }
        }
        guard lettore.status == .completed else { throw ErroreImportazione.illeggibile(nome) }
        try scrittore.chiudi()
        guard scrittore.campioniScritti > 0 else { throw ErroreImportazione.vuoto(nome) }
        return scrittore.durata
    }

    /// Waits for the asynchronous track loading, so that `converti` stays synchronous. Nil if the file doesn't open.
    private static func tracceAudio(di asset: AVURLAsset) -> [AVAssetTrack]? {
        let esito = EsitoTracce()
        let pronto = DispatchSemaphore(value: 0)
        asset.loadTracks(withMediaType: .audio) { tracce, _ in
            esito.tracce = tracce
            pronto.signal()
        }
        pronto.wait()
        return esito.tracce
    }

    /// Written once before the signal, read once after the wait.
    private final class EsitoTracce: @unchecked Sendable {
        var tracce: [AVAssetTrack]?
    }

    /// Feeds the converter one chunk at a time: memory doesn't grow with duration.
    /// Used by a single thread, inside `converti`.
    private final class Lettura: @unchecked Sendable {
        static let campioniPerTratto: AVAudioFrameCount = 65_536
        private let file: AVAudioFile
        private let buffer: AVAudioPCMBuffer
        private(set) var finita = false
        private(set) var fallita = false

        init?(file: AVAudioFile) {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: Self.campioniPerTratto) else {
                return nil
            }
            self.file = file
            self.buffer = buffer
        }

        func prossimo(_ quanti: AVAudioPacketCount, stato: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            guard !finita, file.framePosition < file.length else {
                finita = true
                stato.pointee = .endOfStream
                return nil
            }
            do {
                try file.read(into: buffer, frameCount: min(AVAudioFrameCount(quanti), Self.campioniPerTratto))
            } catch {
                fallita = true
                finita = true
                stato.pointee = .endOfStream
                return nil
            }
            guard buffer.frameLength > 0 else {
                finita = true
                stato.pointee = .endOfStream
                return nil
            }
            stato.pointee = .haveData
            return buffer
        }
    }
}

import AVFoundation
import Foundation
import Testing
@testable import VoceCore

/// Temporary folder for the files to import and for the store.
private struct Banco {
    let radice = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("importa-\(UUID().uuidString)", isDirectory: true)
    var archivio: URL { radice.appendingPathComponent("archivio", isDirectory: true) }

    init() throws {
        try FileManager.default.createDirectory(at: radice, withIntermediateDirectories: true)
    }

    func pulisci() { try? FileManager.default.removeItem(at: radice) }

    func url(_ nome: String) -> URL { radice.appendingPathComponent(nome) }

    func cartella(_ nome: String) throws -> URL {
        let url = radice.appendingPathComponent(nome, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A tone in a float WAV at `frequenza` with `canali` channels.
    @discardableResult
    func audio(_ nome: String, in cartella: URL? = nil, secondi: Double = 1, frequenza: Double = 44_100, canali: AVAudioChannelCount = 2) throws -> URL {
        let url = (cartella ?? radice).appendingPathComponent(nome)
        let formato = AVAudioFormat(standardFormatWithSampleRate: frequenza, channels: canali)!
        let file = try AVAudioFile(forWriting: url, settings: formato.settings)
        let n = AVAudioFrameCount(secondi * frequenza)
        let buffer = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: n)!
        buffer.frameLength = n
        for c in 0..<Int(canali) {
            let p = buffer.floatChannelData![c]
            for i in 0..<Int(n) { p[i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / Float(frequenza)) }
        }
        try file.write(from: buffer)
        return url
    }

    func testo(_ nome: String, in cartella: URL? = nil) throws -> URL {
        let url = (cartella ?? radice).appendingPathComponent(nome)
        try Data("non sono audio".utf8).write(to: url)
        return url
    }

    /// An mp4 or mov (from the extension): mono AAC tone and black 64×64 H.264 at 10 fps.
    @discardableResult
    func video(_ nome: String, secondi: Double = 2, conAudio: Bool = true, conVideo: Bool = true) async throws -> URL {
        let url = radice.appendingPathComponent(nome)
        let scrittore = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mp4" ? .mp4 : .mov)

        var audio: AVAssetWriterInput?
        if conAudio {
            let ingresso = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            scrittore.add(ingresso)
            audio = ingresso
        }
        var immagini: AVAssetWriterInputPixelBufferAdaptor?
        if conVideo {
            let ingresso = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 64,
                AVVideoHeightKey: 64,
            ])
            immagini = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: ingresso, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64,
            ])
            scrittore.add(ingresso)
        }

        let partito = scrittore.startWriting()
        try #require(partito)
        scrittore.startSession(atSourceTime: .zero)

        let campioni = conAudio ? Int(secondi * 44_100) : 0
        let fotogrammi = conVideo ? Int(secondi * 10) : 0
        var campione = 0
        var fotogramma = 0
        // Fed side by side: the writer holds back one input until the other catches up.
        while campione < campioni || fotogramma < fotogrammi {
            var avanzato = false
            if let audio, campione < campioni, audio.isReadyForMoreMediaData {
                let quanti = min(4_410, campioni - campione)
                let aggiunto = audio.append(try tono(da: campione, quanti: quanti))
                try #require(aggiunto)
                campione += quanti
                if campione == campioni { audio.markAsFinished() }
                avanzato = true
            }
            if let immagini, fotogramma < fotogrammi, immagini.assetWriterInput.isReadyForMoreMediaData {
                let aggiunto = immagini.append(try nero(), withPresentationTime: CMTime(value: CMTimeValue(fotogramma), timescale: 10))
                try #require(aggiunto)
                fotogramma += 1
                if fotogramma == fotogrammi { immagini.assetWriterInput.markAsFinished() }
                avanzato = true
            }
            if !avanzato {
                try #require(scrittore.status == .writing)
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        scrittore.endSession(atSourceTime: CMTime(seconds: secondi, preferredTimescale: 44_100))
        await scrittore.finishWriting()
        try #require(scrittore.status == .completed)
        return url
    }

    /// `quanti` samples of a mono 44.1 kHz tone, starting at sample `inizio`.
    private func tono(da inizio: Int, quanti: Int) throws -> CMSampleBuffer {
        let formato = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: AVAudioFrameCount(quanti))!
        buffer.frameLength = AVAudioFrameCount(quanti)
        let p = buffer.floatChannelData![0]
        for i in 0..<quanti { p[i] = 0.5 * sin(Float(inizio + i) * 2 * .pi * 440 / 44_100) }

        var tempi = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44_100),
                                       presentationTimeStamp: CMTime(value: CMTimeValue(inizio), timescale: 44_100),
                                       decodeTimeStamp: .invalid)
        var esito: CMSampleBuffer?
        CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
                             makeDataReadyCallback: nil, refcon: nil, formatDescription: formato.formatDescription,
                             sampleCount: quanti, sampleTimingEntryCount: 1, sampleTimingArray: &tempi,
                             sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &esito)
        let campione = try #require(esito)
        let stato = CMSampleBufferSetDataBufferFromAudioBufferList(campione, blockBufferAllocator: kCFAllocatorDefault,
                                                                   blockBufferMemoryAllocator: kCFAllocatorDefault,
                                                                   flags: 0, bufferList: buffer.audioBufferList)
        try #require(stato == noErr)
        return campione
    }

    /// A black frame.
    private func nero() throws -> CVPixelBuffer {
        var esito: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &esito)
        let pixel = try #require(esito)
        CVPixelBufferLockBaseAddress(pixel, [])
        memset(CVPixelBufferGetBaseAddress(pixel), 0, CVPixelBufferGetDataSize(pixel))
        CVPixelBufferUnlockBaseAddress(pixel, [])
        return pixel
    }
}

@Suite("ImportaRiunione: video")
struct ImportaVideoTests {
    @Test func aSingleMp4OrMovIsAccepted() async throws {
        let b = try Banco(); defer { b.pulisci() }
        for nome in ["call.mp4", "call.mov"] {
            let file = try await b.video(nome)
            #expect(try ImportaRiunione.scegli([file]) == .pronta(.init(microfono: nil, sistema: file)))
        }
    }

    @Test func aMovWithOnlyAudioIsImported() async throws {
        let b = try Banco(); defer { b.pulisci() }
        let file = try await b.video("call.mov", conVideo: false)
        let archivio = try ArchivioRiunioni(cartella: b.archivio)
        let r = try await ImportaRiunione.importa(.init(microfono: nil, sistema: file), in: archivio)
        #expect(abs(r.durata - 2) < 0.1)
    }

    @Test func anMp4WithVideoAndAudioBecomesA16kHzMonoWav() async throws {
        let b = try Banco(); defer { b.pulisci() }
        let file = try await b.video("call.mp4")
        let archivio = try ArchivioRiunioni(cartella: b.archivio)
        let r = try await ImportaRiunione.importa(.init(microfono: nil, sistema: file), in: archivio)
        #expect(abs(r.durata - 2) < 0.1)
        let wav = await archivio.audio(per: r.id, traccia: .sistema)
        let letto = try AVAudioFile(forReading: try #require(wav))
        #expect(letto.fileFormat.sampleRate == 16_000)
        #expect(letto.fileFormat.channelCount == 1)
    }

    @Test func aVideoWithoutAudioIsEmpty() async throws {
        let b = try Banco(); defer { b.pulisci() }
        let file = try await b.video("silent.mp4", conAudio: false)
        let archivio = try ArchivioRiunioni(cartella: b.archivio)
        await #expect(throws: ErroreImportazione.vuoto("silent.mp4")) {
            _ = try await ImportaRiunione.importa(.init(microfono: nil, sistema: file), in: archivio)
        }
    }

    @Test func aTextFileNamedMp4IsUnreadable() async throws {
        let b = try Banco(); defer { b.pulisci() }
        let file = try b.testo("fake.mp4")
        let archivio = try ArchivioRiunioni(cartella: b.archivio)
        await #expect(throws: ErroreImportazione.illeggibile("fake.mp4")) {
            _ = try await ImportaRiunione.importa(.init(microfono: nil, sistema: file), in: archivio)
        }
    }
}

@Suite("ImportaRiunione: quale file va in quale traccia")
struct ImportaSceltaTests {
    @Test func unFileSoloETuttaLaRiunione() throws {
        let b = try Banco(); defer { b.pulisci() }
        let a = try b.audio("chiamata.wav")
        #expect(try ImportaRiunione.scegli([a]) == .pronta(.init(microfono: nil, sistema: a)))
    }

    @Test func unFileSoloAncheSeSiChiamaMicrofono() throws {
        let b = try Banco(); defer { b.pulisci() }
        let a = try b.audio("mic.wav")
        #expect(try ImportaRiunione.scegli([a]) == .pronta(.init(microfono: nil, sistema: a)))
    }

    @Test func cartellaConMicrofonoESistemaIgnoraIlResto() throws {
        let b = try Banco(); defer { b.pulisci() }
        let dir = try b.cartella("riunione")
        let mic = try b.audio("mic.wav", in: dir)
        let sis = try b.audio("system.wav", in: dir)
        try b.audio("recording.wav", in: dir)
        _ = try b.testo("note.json", in: dir)
        #expect(try ImportaRiunione.scegli([dir]) == .pronta(.init(microfono: mic, sistema: sis)))
    }

    @Test func nomiItaliani() throws {
        let b = try Banco(); defer { b.pulisci() }
        let mic = try b.audio("Riunione - microfono.m4a")
        let sis = try b.audio("Riunione - sistema.m4a")
        #expect(try ImportaRiunione.scegli([sis, mic]) == .pronta(.init(microfono: mic, sistema: sis)))
    }

    @Test func dueFileUnoSoloConIlNome() throws {
        let b = try Banco(); defer { b.pulisci() }
        let mic = try b.audio("io-mic.wav")
        let altro = try b.audio("chiamata.wav")
        #expect(try ImportaRiunione.scegli([altro, mic]) == .pronta(.init(microfono: mic, sistema: altro)))
        let sis = try b.audio("system.wav")
        let mio = try b.audio("io.wav")
        #expect(try ImportaRiunione.scegli([sis, mio]) == .pronta(.init(microfono: mio, sistema: sis)))
    }

    @Test func dueFileSenzaNomeSiChiede() throws {
        let b = try Banco(); defer { b.pulisci() }
        let x = try b.audio("a.wav")
        let y = try b.audio("b.wav")
        #expect(try ImportaRiunione.scegli([x, y]) == .daChiedere(x, y))
    }

    @Test func unaParolaDentroUnaltraNonConta() throws {
        let b = try Banco(); defer { b.pulisci() }
        #expect(ImportaRiunione.traccia(dalNome: b.url("michele.wav")) == nil)
        #expect(ImportaRiunione.traccia(dalNome: b.url("ecosystem.wav")) == nil)
        #expect(ImportaRiunione.traccia(dalNome: b.url("2026_mic_01.wav")) == .microfono)
    }

    @Test func treFileSenzaCoppiaSonoTroppi() throws {
        let b = try Banco(); defer { b.pulisci() }
        let file = try ["a.wav", "b.wav", "c.wav"].map { try b.audio($0) }
        #expect(throws: ErroreImportazione.troppiFile) { try ImportaRiunione.scegli(file) }
    }

    @Test func senzaAudioSiDice() throws {
        let b = try Banco(); defer { b.pulisci() }
        let dir = try b.cartella("vuota")
        _ = try b.testo("note.txt", in: dir)
        #expect(throws: ErroreImportazione.nessunAudio) { try ImportaRiunione.scegli([dir]) }
    }

    @Test func loStessoFileDueVolteContaUno() throws {
        let b = try Banco(); defer { b.pulisci() }
        let dir = try b.cartella("r")
        let a = try b.audio("chiamata.wav", in: dir)
        #expect(try ImportaRiunione.scegli([dir, a]) == .pronta(.init(microfono: nil, sistema: a)))
    }
}

@Suite("ImportaRiunione: conversione e archivio")
struct ImportaArchivioTests {
    @Test func convertiA16kHzMono() throws {
        let b = try Banco(); defer { b.pulisci() }
        let sorgente = try b.audio("stereo.wav", secondi: 2, frequenza: 48_000, canali: 2)
        let uscita = b.url("uscita.wav")
        let durata = try ImportaRiunione.converti(sorgente, in: uscita)
        #expect(abs(durata - 2) < 0.05)
        let letto = try AVAudioFile(forReading: uscita)
        #expect(letto.fileFormat.sampleRate == 16_000)
        #expect(letto.fileFormat.channelCount == 1)
        #expect(abs(Double(letto.length) / 16_000 - 2) < 0.05)
    }

    @Test func convertiUnFileNonAudioSiFerma() throws {
        let b = try Banco(); defer { b.pulisci() }
        let finto = try b.testo("finto.wav")
        #expect(throws: ErroreImportazione.illeggibile("finto.wav")) { try ImportaRiunione.converti(finto, in: b.url("u.wav")) }
    }

    @Test func importaDueTracceNellArchivio() async throws {
        let b = try Banco(); defer { b.pulisci() }
        let mic = try b.audio("mic.wav", secondi: 3)
        let sis = try b.audio("system.wav", secondi: 4, frequenza: 16_000, canali: 1)
        let archivio = try ArchivioRiunioni(cartella: b.archivio)

        let r = try await ImportaRiunione.importa(.init(microfono: mic, sistema: sis), in: archivio)

        #expect(r.importata == true)
        #expect(r.app == nil)
        #expect(r.stato == .completa)
        #expect(abs(r.durata - 4) < 0.05)
        #expect(TrascrizioneRiunioni.daTrascrivere(r))
        let fileMic = await archivio.audio(per: r.id, traccia: .microfono)
        let fileSis = await archivio.audio(per: r.id, traccia: .sistema)
        #expect(fileMic?.lastPathComponent == "microfono.wav")
        #expect(fileSis?.lastPathComponent == "sistema.wav")
        // The originals stay.
        #expect(FileManager.default.fileExists(atPath: mic.path))
        #expect(FileManager.default.fileExists(atPath: sis.path))
        // Read back from disk it stays imported.
        let riaperto = try ArchivioRiunioni(cartella: b.archivio)
        #expect(await riaperto.riunioni().first?.importata == true)
    }

    @Test func unFileSoloVaNellaTracciaDegliAltri() async throws {
        let b = try Banco(); defer { b.pulisci() }
        let a = try b.audio("chiamata.wav", secondi: 3)
        let archivio = try ArchivioRiunioni(cartella: b.archivio)
        let r = try await ImportaRiunione.importa(.init(microfono: nil, sistema: a), in: archivio)
        #expect(await archivio.audio(per: r.id, traccia: .microfono) == nil)
        #expect(await archivio.audio(per: r.id, traccia: .sistema) != nil)
    }

    @Test func unFileRottoNonLasciaNiente() async throws {
        let b = try Banco(); defer { b.pulisci() }
        let buono = try b.audio("mic.wav")
        let rotto = try b.testo("system.wav")
        let archivio = try ArchivioRiunioni(cartella: b.archivio)
        await #expect(throws: ErroreImportazione.illeggibile("system.wav")) {
            _ = try await ImportaRiunione.importa(.init(microfono: buono, sistema: rotto), in: archivio)
        }
        #expect(await archivio.riunioni().isEmpty)
        let resti = try FileManager.default.contentsOfDirectory(atPath: b.archivio.path)
        #expect(resti.isEmpty)
    }

    @Test func inizioDallaCreazioneOppureDallaModificaMenoLaDurata() throws {
        let b = try Banco(); defer { b.pulisci() }
        let a = try b.audio("a.wav")
        let creazione = Date(timeIntervalSince1970: 1_000_000)
        let modifica = Date(timeIntervalSince1970: 1_000_600)
        try FileManager.default.setAttributes([.creationDate: creazione, .modificationDate: modifica], ofItemAtPath: a.path)
        #expect(ImportaRiunione.inizio(di: [a], durata: 600) == creazione)
        // A copy: created after the recording.
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: a.path)
        #expect(ImportaRiunione.inizio(di: [a], durata: 600) == creazione)
    }
}

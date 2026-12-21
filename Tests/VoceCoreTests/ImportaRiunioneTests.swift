import AVFoundation
import Foundation
import Testing
@testable import VoceCore

/// Cartella temporanea per i file da importare e per l'archivio.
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

    /// Un tono in un WAV float a `frequenza` con `canali` canali.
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
        // Gli originali restano.
        #expect(FileManager.default.fileExists(atPath: mic.path))
        #expect(FileManager.default.fileExists(atPath: sis.path))
        // Riletta dal disco resta importata.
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
        // Una copia: creata dopo la registrazione.
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: a.path)
        #expect(ImportaRiunione.inizio(di: [a], durata: 600) == creazione)
    }
}

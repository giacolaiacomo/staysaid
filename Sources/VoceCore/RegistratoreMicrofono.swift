import AVFoundation
import Foundation
import os
import Synchronization

public enum ErroreRegistratore: Error, Equatable, Sendable { case permessoNegato, nessunMicrofono, giaInCorso, nonInCorso }

public actor RegistratoreMicrofono: Registratore {
    private enum Stato { case ferma, avvio, registra(SessioneAudio) }

    private var stato: Stato = .ferma
    private var silenzioMassimo: TimeInterval
    private let suSilenzio: @Sendable () -> Void
    private let suLivello: @Sendable (Float) -> Void

    /// `suSilenzio` parte una volta dopo `silenzioMassimo` senza voce; `suLivello` porta 0...1 per l'indicatore.
    public init(silenzioMassimo: TimeInterval = 60, suSilenzio: @escaping @Sendable () -> Void = {}, suLivello: @escaping @Sendable (Float) -> Void = { _ in }) {
        self.silenzioMassimo = silenzioMassimo
        self.suSilenzio = suSilenzio
        self.suLivello = suLivello
    }

    /// Vale dalla prossima registrazione.
    public func imposta(silenzioMassimo: TimeInterval) { self.silenzioMassimo = silenzioMassimo }

    public func avvia(su file: URL) async throws {
        guard case .ferma = stato else { throw ErroreRegistratore.giaInCorso }
        // Lo stato cambia prima del primo await: un secondo avvia rientrante trova giaInCorso.
        stato = .avvio
        do {
            try await Self.verificaPermesso()
            // Una sessione nuova a ogni avvio: motore e coda nuovi, anche se un avvio precedente è rimasto bloccato.
            let sessione = try SessioneAudio(file: file, silenzioMassimo: silenzioMassimo, suSilenzio: suSilenzio, suLivello: suLivello)
            try await sessione.avvia(entro: 3)
            stato = .registra(sessione)
        } catch {
            stato = .ferma
            throw error
        }
    }

    public func ferma() async throws -> TimeInterval {
        guard case .registra(let sessione) = stato else { throw ErroreRegistratore.nonInCorso }
        stato = .ferma
        return await sessione.ferma()
    }

    private static func verificaPermesso() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw ErroreRegistratore.permessoNegato }
        default: throw ErroreRegistratore.permessoNegato
        }
    }
}

private let registro = Logger(subsystem: "voce", category: "registratore")

/// Una registrazione. Il motore vive su `codaMotore`, convertitore, file e rilevatore su `codaScrittura`:
/// ogni proprietà è toccata da una sola coda, da qui `@unchecked Sendable`.
final class SessioneAudio: @unchecked Sendable {
    private let codaMotore = DispatchQueue(label: "voce.registratore.motore")
    private let codaScrittura = DispatchQueue(label: "voce.registratore.scrittura")
    /// Letta dalla callback audio: falsa a sessione chiusa, i buffer che arrivano dopo si scartano.
    private let attiva = Atomic<Bool>(true)

    private let suSilenzio: @Sendable () -> Void
    private let suLivello: @Sendable (Float) -> Void
    private let formatoUscita: AVAudioFormat

    // Solo su codaMotore.
    private var motore: AVAudioEngine?
    private var osservatore: (any NSObjectProtocol)?
    private var generazione = 0
    private var idRiconfigurazione = 0
    private var finita = false

    // Solo su codaScrittura.
    private let scrittore: ScrittoreWAV
    private var rilevatore: RilevatoreSilenzio
    private var convertitore: AVAudioConverter?
    private var generazioneConvertitore = -1
    private var chiusa = false
    private var ultimoLivello: ContinuousClock.Instant?

    init(file: URL, silenzioMassimo: TimeInterval, suSilenzio: @escaping @Sendable () -> Void, suLivello: @escaping @Sendable (Float) -> Void) throws {
        guard let formato = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(ScrittoreWAV.frequenza), channels: 1, interleaved: true) else {
            throw ErroreRegistratore.nessunMicrofono
        }
        formatoUscita = formato
        scrittore = try ScrittoreWAV(url: file)
        rilevatore = RilevatoreSilenzio(silenzioMassimo: silenzioMassimo)
        self.suSilenzio = suSilenzio
        self.suLivello = suLivello
    }

    // MARK: Avvio e arresto

    func avvia(entro limite: TimeInterval) async throws {
        do {
            try await Self.esegui(su: codaMotore, entro: limite) { try self.avviaMotore() }
        } catch {
            abbandona()
            throw ErroreRegistratore.nessunMicrofono
        }
    }

    /// Ferma il motore, svuota la coda e il convertitore, chiude il file. Restituisce la durata scritta.
    func ferma() async -> TimeInterval {
        // Se la coda del motore è bloccata si chiude il file lo stesso: il blocco che smonta girerà quando si sblocca.
        _ = try? await Self.esegui(su: codaMotore, entro: 2) {
            self.smontaMotore()
            self.finita = true
        }
        attiva.store(false, ordering: .relaxed)
        // La coda è seriale: questo blocco gira dopo tutti i buffer già consegnati.
        return await withCheckedContinuation { continuazione in
            codaScrittura.async { continuazione.resume(returning: self.chiudiScrittura(svuota: true)) }
        }
    }

    /// Avvio fallito o scaduto: niente più audio, file chiuso, motore smontato appena la sua coda è libera.
    private func abbandona() {
        attiva.store(false, ordering: .relaxed)
        codaMotore.async {
            self.smontaMotore()
            self.finita = true
        }
        codaScrittura.async { _ = self.chiudiScrittura(svuota: false) }
    }

    // MARK: Motore (codaMotore)

    private func avviaMotore() throws {
        let nuovo = AVAudioEngine()
        Microfoni.applica(a: nuovo)
        let ingresso = nuovo.inputNode
        let formato = ingresso.outputFormat(forBus: 0)
        guard formato.sampleRate > 0, formato.channelCount > 0 else { throw ErroreRegistratore.nessunMicrofono }
        generazione += 1
        let gen = generazione
        ingresso.installTap(onBus: 0, bufferSize: 4096, format: formato) { [weak self] buffer, _ in
            self?.ricevi(buffer, generazione: gen)
        }
        let id = ObjectIdentifier(nuovo)
        let oss = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nuovo, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.codaMotore.async { self.cambioConfigurazione(di: id) }
        }
        nuovo.prepare()
        do {
            try nuovo.start()
        } catch {
            NotificationCenter.default.removeObserver(oss)
            ingresso.removeTap(onBus: 0)
            throw ErroreRegistratore.nessunMicrofono
        }
        motore = nuovo
        osservatore = oss
    }

    private func smontaMotore() {
        if let oss = osservatore {
            NotificationCenter.default.removeObserver(oss)
            osservatore = nil
        }
        if let m = motore {
            m.stop()
            m.inputNode.removeTap(onBus: 0)
            motore = nil
        }
    }

    /// Cuffie collegate o staccate: motore, tap e convertitore nuovi, stesso file.
    private func cambioConfigurazione(di id: ObjectIdentifier) {
        guard !finita, let m = motore, ObjectIdentifier(m) == id else { return }
        idRiconfigurazione += 1
        smontaMotore()
        riprova(idRiconfigurazione, tentativo: 0)
    }

    /// Primo tentativo subito, poi ogni 0,5 s fino a 5 s; se nessuno riesce la registrazione si chiude.
    private func riprova(_ id: Int, tentativo: Int) {
        guard !finita, id == idRiconfigurazione else { return }
        do {
            try avviaMotore()
            registro.info("microfono ripreso dopo un cambio di dispositivo")
        } catch {
            if tentativo < 10 {
                codaMotore.asyncAfter(deadline: .now() + 0.5) { self.riprova(id, tentativo: tentativo + 1) }
            } else {
                registro.error("microfono non ripreso dopo un cambio di dispositivo, registrazione chiusa")
                interrompi()
            }
        }
    }

    private func interrompi() {
        finita = true
        attiva.store(false, ordering: .relaxed)
        codaScrittura.async {
            _ = self.chiudiScrittura(svuota: true)
            self.suSilenzio()
        }
    }

    // MARK: Callback audio

    /// Thread audio: niente disco, niente attese. Copia il buffer e lo passa alla coda di scrittura.
    private func ricevi(_ buffer: AVAudioPCMBuffer, generazione: Int) {
        guard attiva.load(ordering: .relaxed), let copia = Self.copia(buffer) else { return }
        let pacchetto = Pacchetto(buffer: copia, generazione: generazione)
        codaScrittura.async { self.scrivi(pacchetto) }
    }

    private static func copia(_ sorgente: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard sorgente.frameLength > 0,
              let copia = AVAudioPCMBuffer(pcmFormat: sorgente.format, frameCapacity: sorgente.frameLength) else { return nil }
        copia.frameLength = sorgente.frameLength
        let da = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: sorgente.audioBufferList))
        let a = UnsafeMutableAudioBufferListPointer(copia.mutableAudioBufferList)
        for i in 0..<min(da.count, a.count) {
            guard let s = da[i].mData, let d = a[i].mData else { continue }
            let byte = min(da[i].mDataByteSize, a[i].mDataByteSize)
            memcpy(d, s, Int(byte))
            a[i].mDataByteSize = byte
        }
        return copia
    }

    // MARK: Scrittura (codaScrittura)

    private func scrivi(_ pacchetto: Pacchetto) {
        guard !chiusa else { return }
        if convertitore == nil || pacchetto.generazione != generazioneConvertitore {
            // Motore nuovo: il resto del convertitore vecchio va scritto prima di cambiarlo.
            svuotaConvertitore()
            let nuovo = AVAudioConverter(from: pacchetto.buffer.format, to: formatoUscita)
            nuovo?.downmix = true
            convertitore = nuovo
            generazioneConvertitore = pacchetto.generazione
            if nuovo == nil { registro.error("formato del microfono non convertibile") }
        }
        guard let conv = convertitore else { return }
        converti(conv, Fornitura(pacchetto.buffer))
    }

    private func svuotaConvertitore() {
        guard let conv = convertitore else { return }
        converti(conv, Fornitura(nil))
        convertitore = nil
    }

    /// Con un buffer lo converte; senza (`Fornitura(nil)`) chiude il flusso e scrive ciò che il convertitore tiene ancora.
    private func converti(_ conv: AVAudioConverter, _ fornitura: Fornitura) {
        let frameIngresso = Double(fornitura.frame)
        let capacita = AVAudioFrameCount(frameIngresso * formatoUscita.sampleRate / conv.inputFormat.sampleRate) + 1024
        for _ in 0..<64 {
            guard let uscita = AVAudioPCMBuffer(pcmFormat: formatoUscita, frameCapacity: capacita) else { return }
            var errore: NSError?
            let esito = conv.convert(to: uscita, error: &errore) { _, statoIngresso in
                if let b = fornitura.prendi() {
                    statoIngresso.pointee = .haveData
                    return b
                }
                statoIngresso.pointee = fornitura.fineFlusso ? .endOfStream : .noDataNow
                return nil
            }
            accogli(uscita)
            if esito == .error { registro.error("conversione audio fallita") }
            if esito != .haveData { return }
        }
    }

    private func accogli(_ uscita: AVAudioPCMBuffer) {
        guard uscita.frameLength > 0, let canale = uscita.int16ChannelData?[0] else { return }
        let campioni = UnsafeBufferPointer(start: canale, count: Int(uscita.frameLength))
        do { try scrittore.scrivi(campioni) } catch { registro.error("scrittura del file audio fallita") }
        let esito = rilevatore.aggiungi(campioni)
        if esito.silenzio { suSilenzio() }
        if let livello = esito.livelli.last {
            let adesso = ContinuousClock.now
            if ultimoLivello.map({ adesso - $0 >= .milliseconds(50) }) ?? true {
                ultimoLivello = adesso
                suLivello(livello)
            }
        }
    }

    private func chiudiScrittura(svuota: Bool) -> TimeInterval {
        if !chiusa {
            if svuota { svuotaConvertitore() }
            convertitore = nil
            chiusa = true
            do { try scrittore.chiudi() } catch { registro.error("chiusura del file audio fallita") }
        }
        return scrittore.durata
    }

    // MARK: Attese con scadenza

    /// Esegue `lavoro` su `coda`. Se non finisce entro `limite` riprende con `nessunMicrofono` senza aspettarlo.
    private static func esegui<T: Sendable>(su coda: DispatchQueue, entro limite: TimeInterval, _ lavoro: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuazione in
            let unica = RipresaUnica(continuazione)
            coda.async { unica.riprendi(Result { try lavoro() }) }
            DispatchQueue.global().asyncAfter(deadline: .now() + limite) {
                unica.riprendi(.failure(ErroreRegistratore.nessunMicrofono))
            }
        }
    }
}

/// Buffer copiato dalla callback; passa a una sola coda, che ne diventa l'unica proprietaria.
private struct Pacchetto: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let generazione: Int
}

/// Ingresso del convertitore: il buffer si consegna una volta sola. Usata solo su codaScrittura.
private final class Fornitura: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    let frame: AVAudioFrameCount
    let fineFlusso: Bool

    init(_ buffer: AVAudioPCMBuffer?) {
        self.buffer = buffer
        frame = buffer?.frameLength ?? 0
        fineFlusso = buffer == nil
    }

    func prendi() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

private final class RipresaUnica<T: Sendable>: Sendable {
    private let continuazione: Mutex<CheckedContinuation<T, any Error>?>

    init(_ continuazione: CheckedContinuation<T, any Error>) { self.continuazione = Mutex(continuazione) }

    func riprendi(_ risultato: Result<T, any Error>) {
        let c = continuazione.withLock { c in
            let presa = c
            c = nil
            return presa
        }
        c?.resume(with: risultato)
    }
}

// MARK: - File WAV

/// WAV PCM 16 bit mono 16 kHz scritto mentre si registra. L'intestazione nasce con lunghezze a zero
/// e si aggiorna in `chiudi()`; se l'app muore prima, il motore legge la lunghezza vera del file.
final class ScrittoreWAV {
    static let frequenza = 16_000
    static let byteIntestazione = 44

    private let handle: FileHandle
    private(set) var campioniScritti = 0
    private var chiuso = false

    var durata: TimeInterval { Double(campioniScritti) / Double(Self.frequenza) }

    init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: Self.intestazione(byteDati: 0)) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    deinit { try? handle.close() }

    /// Scrive subito su disco: FileHandle non tiene buffer in memoria.
    func scrivi(_ campioni: UnsafeBufferPointer<Int16>) throws {
        guard !chiuso, !campioni.isEmpty else { return }
        // Mac Intel e Apple Silicon sono little endian come il formato WAV.
        try handle.write(contentsOf: Data(buffer: campioni))
        campioniScritti += campioni.count
    }

    func scrivi(_ campioni: [Int16]) throws {
        try campioni.withUnsafeBufferPointer { try scrivi($0) }
    }

    func chiudi() throws {
        guard !chiuso else { return }
        chiuso = true
        let byteDati = UInt32(clamping: campioniScritti * 2)
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: Self.le(byteDati &+ 36))
        try handle.seek(toOffset: 40)
        try handle.write(contentsOf: Self.le(byteDati))
        try handle.synchronize()
        try handle.close()
    }

    static func intestazione(byteDati: UInt32) -> Data {
        var d = Data()
        d.append(contentsOf: Array("RIFF".utf8)); d.append(le(byteDati &+ 36))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); d.append(le(UInt32(16)))
        d.append(le(UInt16(1)))                       // PCM
        d.append(le(UInt16(1)))                       // mono
        d.append(le(UInt32(frequenza)))
        d.append(le(UInt32(frequenza * 2)))           // byte al secondo
        d.append(le(UInt16(2)))                       // byte per campione
        d.append(le(UInt16(16)))                      // bit per campione
        d.append(contentsOf: Array("data".utf8)); d.append(le(byteDati))
        return d
    }

    private static func le<T: FixedWidthInteger>(_ v: T) -> Data {
        withUnsafeBytes(of: v.littleEndian) { Data($0) }
    }
}

// MARK: - Silenzio e livello

/// Lavora sui campioni a 16 kHz già convertiti. Silenzio: RMS sotto -50 dBFS su finestre di 0,1 s;
/// livello: una misura ogni 0,05 s, da -60 dBFS (0) a -10 dBFS (1).
struct RilevatoreSilenzio: Sendable {
    struct Esito: Equatable, Sendable {
        var silenzio = false
        var livelli: [Float] = []
    }

    static let campioniFinestra = 1_600
    static let campioniLivello = 800
    static let sogliaSilenzio = -50.0

    let finestreMassime: Int
    private(set) var scattato = false
    private var finestreSilenziose = 0
    private var sommaFinestra = 0.0
    private var contaFinestra = 0
    private var sommaLivello = 0.0
    private var contaLivello = 0

    init(silenzioMassimo: TimeInterval) {
        // Il margine evita che 0,3 × 10 = 3,000…04 diventi 4 finestre.
        finestreMassime = max(1, Int((silenzioMassimo * 10 - 1e-6).rounded(.up)))
    }

    mutating func aggiungi(_ campioni: some Sequence<Int16>) -> Esito {
        var esito = Esito()
        for c in campioni {
            let v = Double(c) / 32_768
            let q = v * v
            sommaLivello += q
            contaLivello += 1
            if contaLivello == Self.campioniLivello {
                esito.livelli.append(Self.livello(Self.decibel(sommaLivello / Double(contaLivello))))
                sommaLivello = 0; contaLivello = 0
            }
            sommaFinestra += q
            contaFinestra += 1
            if contaFinestra == Self.campioniFinestra {
                if Self.decibel(sommaFinestra / Double(contaFinestra)) < Self.sogliaSilenzio {
                    finestreSilenziose += 1
                } else {
                    finestreSilenziose = 0
                }
                sommaFinestra = 0; contaFinestra = 0
                if !scattato, finestreSilenziose >= finestreMassime {
                    scattato = true
                    esito.silenzio = true
                }
            }
        }
        return esito
    }

    /// dBFS dalla media dei quadrati: 20·log10(RMS) = 10·log10(media).
    static func decibel(_ mediaQuadrati: Double) -> Double {
        mediaQuadrati > 0 ? 10 * log10(mediaQuadrati) : -.infinity
    }

    static func livello(_ db: Double) -> Float {
        Float(min(1, max(0, (db + 60) / 50)))
    }
}

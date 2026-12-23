import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os
import Synchronization

public enum ErroreSistema: Error, Equatable, Sendable { case nonDisponibile }

/// Audio of all apps except Staysaid, via a Core Audio tap.
public actor RegistratoreSistema: RegistratoreTraccia {
    private var sessione: SessioneSistema?
    private let controllo: ControlloTracce

    public init(controllo: ControlloTracce = ControlloTracce()) { self.controllo = controllo }

    public func avvia(su file: URL, origine: OrigineTempo, suEvento: @escaping @Sendable (EventoTraccia) -> Void) async throws {
        guard sessione == nil else { throw ErroreRegistratore.giaInCorso }
        let nuova: SessioneSistema
        do {
            nuova = try SessioneSistema(file: file, origine: origine, controllo: controllo, suEvento: suEvento)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw ErroreSistema.nonDisponibile
        }
        // Before the first await: a reentrant second start finds giaInCorso.
        sessione = nuova
        do {
            try await nuova.avvia(entro: 5)
        } catch {
            if sessione === nuova { sessione = nil }
            throw ErroreSistema.nonDisponibile
        }
    }

    public func ferma(a host: UInt64) async -> TimeInterval {
        guard let s = sessione else { return 0 }
        sessione = nil
        return await s.ferma(a: host)
    }

    /// Plays a short Staysaid sound and checks that it hears it: true if macOS allows capturing audio. The first time it triggers the permission prompt.
    public static func provaPermesso() async -> Bool {
        let suono = SuonoProva()
        guard suono.avvia() else { return false }
        let sonda = SondaPermesso()
        var sentito = false
        // Creating the tap waits for the answer to the permission prompt: the limit is generous.
        if await sonda.avvia(entro: 120) {
            let fine = ContinuousClock.now.advanced(by: .seconds(3))
            while ContinuousClock.now < fine {
                if sonda.sentito.load(ordering: .relaxed) { sentito = true; break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        await sonda.smonta(entro: 2)
        suono.ferma()
        return sentito
    }
}

private let registroSistema = Logger(subsystem: "voce", category: "sistema")

// MARK: - Session

/// One recording. Queues and owners:
/// - `codaControllo`: all Core Audio calls that create and tear down (they can block);
/// - `codaStato`: watchdog, loss, timers, `persa`/`ripresa`/`muta` events; never calls Core Audio;
/// - `codaSonda`: reads every second which processes are playing;
/// - `codaScrittura`: converter and file.
/// Every non-atomic property is touched by a single queue, hence `@unchecked Sendable`.
private final class SessioneSistema: @unchecked Sendable {
    /// Queued packets beyond which we drop: memory stays bounded even if the disk stalls.
    private static let massimoInAttesa = 4_000
    /// A buffer that doesn't follow the previous one within this gap opens a new stretch.
    private static let salto: TimeInterval = 0.05

    private let file: URL
    private let origine: OrigineTempo
    private let controllo: ControlloTracce
    private let suEvento: @Sendable (EventoTraccia) -> Void

    private let codaControllo = DispatchQueue(label: "voce.sistema.controllo")
    private let codaIO = DispatchQueue(label: "voce.sistema.io", qos: .userInteractive)
    private let codaStato = DispatchQueue(label: "voce.sistema.stato", qos: .userInitiated)
    private let codaSonda = DispatchQueue(label: "voce.sistema.sonda", qos: .utility)
    private let codaScrittura = DispatchQueue(label: "voce.sistema.scrittura", qos: .userInitiated)

    // Shared between queues.
    /// False once the session is closed: the callback drops everything.
    private let attiva = Atomic<Bool>(true)
    /// True once `ferma` has arrived (or the start failed): no more reattaching.
    private let fermata = Atomic<Bool>(false)
    /// Run in use: buffers from previous runs are dropped.
    private let generazioneAttiva = Atomic<Int>(0)
    /// `mach_continuous_time` of the last delivered buffer; 0 if none.
    private let ultimoBuffer = Atomic<UInt64>(0)
    private let inAttesa = Atomic<Int>(0)
    /// Host time of `ferma`: samples past it are dropped. 0 if not set.
    private let limite = Atomic<UInt64>(0)
    /// True after `persa`: the first accepted buffer asks for `ripresa`.
    private let attesaRipresa = Atomic<Bool>(false)
    private let muta: Mutex<MutaSistema>

    // Only on codaControllo.
    private var aggancio: AggancioSistema?
    private var ascoltoUscita: AudioObjectPropertyListenerBlock?
    private var generazione = 0
    private var smontata = false

    // Only on codaStato.
    private var guardiano = GuardianoSistema()
    private var perdita = PerditaSistema()
    private var altroSuonaDa: TimeInterval?
    private var agganciatoDa: TimeInterval = 0
    private var riagganciaInCorso = false
    private var daRifare = false
    private var timerStato: DispatchSourceTimer?
    private var ultimoTic: (continuo: TimeInterval, assoluto: TimeInterval)?

    // Only on codaSonda.
    private var timerSonda: DispatchSourceTimer?

    // Only on codaScrittura.
    private let scrittore: ScrittoreAllineato
    private var convertitore: ConvertitoreSistema?
    private var generazioneVista = 0
    private var hostAtteso: UInt64?
    private var scritturaChiusa = false
    private var scritturaSegnalata = false

    init(file: URL, origine: OrigineTempo, controllo: ControlloTracce, suEvento: @escaping @Sendable (EventoTraccia) -> Void) throws {
        self.file = file
        self.origine = origine
        self.controllo = controllo
        self.suEvento = suEvento
        scrittore = try ScrittoreAllineato(url: file, origine: origine)
        muta = Mutex(MutaSistema(inizio: OrologioSistema.continuo()))
    }

    // MARK: Start and stop

    func avvia(entro limite: TimeInterval) async throws {
        let esito = await eseguiEntro(codaControllo, limite) { try self.avvioCoreAudio() }
        guard case .success = esito else {
            registroSistema.error("traccia di sistema non disponibile")
            await abbandona()
            throw ErroreSistema.nonDisponibile
        }
        codaStato.async { self.partenzaStato() }
        codaSonda.async { self.partenzaSonda() }
    }

    func ferma(a host: UInt64) async -> TimeInterval {
        limite.store(max(host, 1), ordering: .sequentiallyConsistent)
        fermata.store(true, ordering: .sequentiallyConsistent)
        // If Core Audio is stuck the file is closed anyway: the teardown will run when the queue frees up.
        _ = await eseguiEntro(codaControllo, 2) { self.smontaTutto() }
        attiva.store(false, ordering: .sequentiallyConsistent)
        codaStato.async {
            self.timerStato?.cancel()
            self.timerStato = nil
        }
        codaSonda.async {
            self.timerSonda?.cancel()
            self.timerSonda = nil
        }
        // The queue is serial: this block runs after all the buffers already delivered.
        return await withCheckedContinuation { continuazione in
            codaScrittura.async { continuazione.resume(returning: self.chiudiScrittura(a: host)) }
        }
    }

    /// Start failed or timed out: Core Audio objects torn down as soon as the queue is free, file closed and deleted.
    private func abbandona() async {
        fermata.store(true, ordering: .sequentiallyConsistent)
        attiva.store(false, ordering: .sequentiallyConsistent)
        codaControllo.async { self.smontaTutto() }
        await withCheckedContinuation { (continuazione: CheckedContinuation<Void, Never>) in
            codaScrittura.async {
                if !self.scritturaChiusa {
                    self.scritturaChiusa = true
                    self.convertitore = nil
                    try? self.scrittore.chiudi(a: self.origine.host)
                }
                try? FileManager.default.removeItem(at: self.file)
                continuazione.resume()
            }
        }
    }

    // MARK: Core Audio (codaControllo)

    private func avvioCoreAudio() throws {
        guard !smontata else { throw ErroreSistema.nonDisponibile }
        let ascolto: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.richiediRiaggancio() }
        var indirizzo = CoreAudioSistema.proprieta(kAudioHardwarePropertyDefaultOutputDevice)
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &indirizzo, codaStato, ascolto) == noErr {
            ascoltoUscita = ascolto
        }
        do {
            try riaggancia()
        } catch {
            smontaTutto()
            throw error
        }
    }

    /// New run: new tap, aggregate, IOProc; the writer rebuilds the converter on the run's first buffer.
    private func riaggancia() throws {
        guard !smontata else { throw ErroreSistema.nonDisponibile }
        if let vecchio = aggancio {
            CoreAudioSistema.smonta(vecchio)
            aggancio = nil
        }
        generazione += 1
        let gen = generazione
        generazioneAttiva.store(gen, ordering: .sequentiallyConsistent)
        // If Staysaid has no audio object yet there is nothing to exclude.
        let esclusi = CoreAudioSistema.oggettoProcesso(getpid()).map { [$0] } ?? []
        let descrizione = CATapDescription(monoGlobalTapButExcludeProcesses: esclusi)
        descrizione.isPrivate = true
        descrizione.muteBehavior = .unmuted
        let ascolto: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.cambioGiro(gen) }
        aggancio = try CoreAudioSistema.crea(descrizione, codaIO: codaIO, ascolto: ascolto, codaAscolto: codaStato) { formato in
            let giro = GiroSistema(generazione: gen, formato: formato)
            return { [weak self] _, ingresso, tempo, _, _ in self?.ricevi(ingresso, tempo: tempo, giro: giro) }
        }
    }

    private func smontaTutto() {
        smontata = true
        if let ascolto = ascoltoUscita {
            var indirizzo = CoreAudioSistema.proprieta(kAudioHardwarePropertyDefaultOutputDevice)
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &indirizzo, codaStato, ascolto)
            ascoltoUscita = nil
        }
        if let a = aggancio {
            CoreAudioSistema.smonta(a)
            aggancio = nil
        }
    }

    // MARK: State (codaStato)

    private func partenzaStato() {
        guard !fermata.load(ordering: .sequentiallyConsistent) else { return }
        agganciatoDa = OrologioSistema.continuo()
        let timer = DispatchSource.makeTimerSource(queue: codaStato)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.tic() }
        timer.resume()
        timerStato = timer
    }

    /// Default output changed, aggregate died, format changed, wake, watchdog or an error to retry.
    private func richiediRiaggancio() {
        guard !fermata.load(ordering: .sequentiallyConsistent) else { return }
        if riagganciaInCorso {
            daRifare = true
            return
        }
        riagganciaInCorso = true
        // The old run is torn down right away: from here the track is not attached.
        perdita.errore(a: OrologioSistema.continuo())
        codaControllo.async {
            let esito = Result { try self.riaggancia() }
            self.codaStato.async { self.esitoRiaggancio(esito) }
        }
    }

    private func esitoRiaggancio(_ esito: Result<Void, any Error>) {
        riagganciaInCorso = false
        guard !fermata.load(ordering: .sequentiallyConsistent) else { return }
        switch esito {
        case .success:
            perdita.agganciato()
            agganciatoDa = OrologioSistema.continuo()
        case .failure:
            registroSistema.debug("riaggancio della traccia di sistema fallito, riprovo")
            codaStato.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.perdita.da != nil else { return }
                self.richiediRiaggancio()
            }
        }
        if daRifare {
            daRifare = false
            richiediRiaggancio()
        }
    }

    /// Listener on a run's tap or aggregate: counts only if it is the run in use.
    private func cambioGiro(_ gen: Int) {
        guard gen == generazioneAttiva.load(ordering: .sequentiallyConsistent) else { return }
        richiediRiaggancio()
    }

    private func tic() {
        guard !fermata.load(ordering: .sequentiallyConsistent) else { return }
        let continuo = OrologioSistema.continuo()
        let assoluto = OrologioSistema.assoluto()
        let precedente = ultimoTic
        ultimoTic = (continuo, assoluto)
        if let precedente, OrologioSistema.haDormito(deltaContinuo: continuo - precedente.continuo, deltaAssoluto: assoluto - precedente.assoluto) {
            registroSistema.info("risveglio: riaggancio della traccia di sistema")
            richiediRiaggancio()
        }
        if muta.withLock({ $0.controlla(adesso: continuo) }) { suEvento(.muta) }
        if perdita.controlla(adesso: continuo) {
            attesaRipresa.store(true, ordering: .sequentiallyConsistent)
            registroSistema.error("traccia di sistema persa, riprovo")
            suEvento(.persa)
        }
        guard !riagganciaInCorso, perdita.da == nil else { return }
        let tick = ultimoBuffer.load(ordering: .relaxed)
        let buffer = tick == 0 ? nil : OrologioSistema.secondi(tick)
        if guardiano.controlla(adesso: continuo, altroSuonaDa: altroSuonaDa, ultimoBuffer: buffer, agganciatoDa: agganciatoDa) {
            registroSistema.info("un'app suona ma non arriva audio: riaggancio")
            richiediRiaggancio()
        }
    }

    private func segnalaRipresa() {
        guard perdita.buffer() else { return }
        registroSistema.info("traccia di sistema ripresa")
        suEvento(.ripresa)
    }

    // MARK: Process probe (codaSonda)

    private func partenzaSonda() {
        guard !fermata.load(ordering: .sequentiallyConsistent) else { return }
        let timer = DispatchSource.makeTimerSource(queue: codaSonda)
        timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.sonda() }
        timer.resume()
        timerSonda = timer
    }

    private func sonda() {
        guard !fermata.load(ordering: .sequentiallyConsistent) else { return }
        let suona = CoreAudioSistema.altroProcessoSuona(escluso: getpid())
        let adesso = OrologioSistema.continuo()
        codaStato.async {
            if suona {
                if self.altroSuonaDa == nil { self.altroSuonaDa = adesso }
            } else {
                self.altroSuonaDa = nil
            }
        }
    }

    // MARK: Audio callback (codaIO)

    /// No disk, no waiting: copies the buffer and hands it to the write queue.
    private func ricevi(_ ingresso: UnsafePointer<AudioBufferList>, tempo: UnsafePointer<AudioTimeStamp>, giro: GiroSistema) {
        guard attiva.load(ordering: .relaxed), giro.generazione == generazioneAttiva.load(ordering: .relaxed) else { return }
        let arrivo = mach_absolute_time()
        ultimoBuffer.store(mach_continuous_time(), ordering: .relaxed)
        guard inAttesa.load(ordering: .relaxed) < Self.massimoInAttesa,
              let copia = CoreAudioSistema.copia(ingresso, giro: giro) else { return }
        let host = OrologioSistema.hostPrimoCampione(tempo.pointee, arrivo: arrivo, frame: Int(copia.frameLength), frequenza: giro.frequenza)
        _ = inAttesa.wrappingAdd(1, ordering: .relaxed)
        let pacchetto = PacchettoSistema(buffer: copia, host: host, generazione: giro.generazione)
        codaScrittura.async { self.scrivi(pacchetto) }
    }

    // MARK: Writing (codaScrittura)

    private func scrivi(_ pacchetto: PacchettoSistema) {
        _ = inAttesa.wrappingSubtract(1, ordering: .relaxed)
        guard !scritturaChiusa else { return }
        // No buffer from an old run after the new one.
        guard pacchetto.generazione >= generazioneVista,
              pacchetto.generazione >= generazioneAttiva.load(ordering: .relaxed) else { return }
        if attesaRipresa.load(ordering: .relaxed), attesaRipresa.exchange(false, ordering: .sequentiallyConsistent) {
            codaStato.async { self.segnalaRipresa() }
        }
        let buffer = pacchetto.buffer
        let durata = Double(buffer.frameLength) / buffer.format.sampleRate
        let salto = hostAtteso.map { abs(OrologioSistema.differenza(pacchetto.host, $0)) > Self.salto } ?? false
        if convertitore == nil || pacchetto.generazione != generazioneVista || salto {
            // New run or new stretch: the converter's remainder must be written before replacing it.
            svuotaConvertitore()
            convertitore = ConvertitoreSistema(da: buffer.format)
            generazioneVista = pacchetto.generazione
            if convertitore == nil { registroSistema.error("formato della traccia di sistema non convertibile") }
        }
        hostAtteso = pacchetto.host &+ OrologioSistema.ticks(durata)
        guard let conv = convertitore else { return }
        scriviCampioni(conv.converti(buffer), host: pacchetto.host)
    }

    private func svuotaConvertitore() {
        guard let conv = convertitore else { return }
        convertitore = nil
        // The rest follows what is already written, with no gaps.
        scriviCampioni(conv.svuota(), host: origine.host &+ OrologioSistema.ticks(scrittore.durata))
    }

    private func scriviCampioni(_ campioni: [Int16], host: UInt64) {
        guard !campioni.isEmpty else { return }
        var quanti = campioni.count
        let fine = limite.load(ordering: .sequentiallyConsistent)
        if fine != 0 {
            quanti = OrologioSistema.campioniEntro(limite: fine, host: host, quanti: quanti)
            guard quanti > 0 else { return }
        }
        let parte = campioni[..<quanti]
        let adesso = OrologioSistema.continuo()
        muta.withLock { $0.campioni(parte, a: adesso) }
        do {
            if controllo.inPausa {
                // Paused: time runs, voices don't reach the disk.
                try [Int16](repeating: 0, count: parte.count).withUnsafeBufferPointer { try scrittore.scrivi($0, host: host) }
                controllo.misura([0], traccia: .sistema)
            } else {
                try parte.withUnsafeBufferPointer { try scrittore.scrivi($0, host: host) }
                controllo.misura(parte, traccia: .sistema)
            }
        } catch {
            segnalaScrittura()
        }
    }

    /// Only once; capture goes on.
    private func segnalaScrittura() {
        guard !scritturaSegnalata else { return }
        scritturaSegnalata = true
        registroSistema.error("scrittura della traccia di sistema fallita")
        suEvento(.scritturaFallita)
    }

    private func chiudiScrittura(a host: UInt64) -> TimeInterval {
        if !scritturaChiusa {
            svuotaConvertitore()
            scritturaChiusa = true
            do { try scrittore.chiudi(a: host) } catch { registroSistema.error("chiusura della traccia di sistema fallita") }
        }
        return scrittore.durata
    }
}

/// Format of a run, captured by its IOProc.
private final class GiroSistema: @unchecked Sendable {
    let generazione: Int
    let formato: AVAudioFormat
    let frequenza: Double
    let bytePerFrame: Int

    init(generazione: Int, formato: AVAudioFormat) {
        self.generazione = generazione
        self.formato = formato
        frequenza = formato.sampleRate
        bytePerFrame = Int(formato.streamDescription.pointee.mBytesPerFrame)
    }
}

/// Buffer copied by the callback; passed to a single queue, which becomes its sole owner.
private struct PacchettoSistema: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let host: UInt64
    let generazione: Int
}

// MARK: - Core Audio

/// Core Audio objects of a run; whatever is missing stayed unknown or nil. Touched by a single queue.
private struct AggancioSistema {
    var tap = AudioObjectID(kAudioObjectUnknown)
    var aggregato = AudioObjectID(kAudioObjectUnknown)
    var io: AudioDeviceIOProcID?
    var avviato = false
    var ascolto: AudioObjectPropertyListenerBlock?
    var codaAscolto: DispatchQueue?
    var ascoltoVivo = false
    var ascoltoFormato = false
}

private enum CoreAudioSistema {
    static func proprieta(_ selettore: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selettore, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func leggi<T: BitwiseCopyable>(_ oggetto: AudioObjectID, _ selettore: AudioObjectPropertySelector, _ iniziale: T) -> T? {
        var indirizzo = proprieta(selettore)
        var valore = iniziale
        var dimensione = UInt32(MemoryLayout<T>.size)
        let stato = withUnsafeMutableBytes(of: &valore) { byte in
            AudioObjectGetPropertyData(oggetto, &indirizzo, 0, nil, &dimensione, byte.baseAddress!)
        }
        return stato == noErr ? valore : nil
    }

    /// Audio object of a process; nil until the process has used audio.
    static func oggettoProcesso(_ pid: pid_t) -> AudioObjectID? {
        var indirizzo = proprieta(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualificatore = pid
        var oggetto = AudioObjectID(kAudioObjectUnknown)
        var dimensione = UInt32(MemoryLayout<AudioObjectID>.size)
        let stato = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &indirizzo, UInt32(MemoryLayout<pid_t>.size), &qualificatore, &dimensione, &oggetto)
        return stato == noErr && oggetto != kAudioObjectUnknown ? oggetto : nil
    }

    static func altroProcessoSuona(escluso pid: pid_t) -> Bool {
        let sistema = AudioObjectID(kAudioObjectSystemObject)
        var indirizzo = proprieta(kAudioHardwarePropertyProcessObjectList)
        var dimensione: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sistema, &indirizzo, 0, nil, &dimensione) == noErr, dimensione > 0 else { return false }
        var lista = [AudioObjectID](repeating: 0, count: Int(dimensione) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sistema, &indirizzo, 0, nil, &dimensione, &lista) == noErr else { return false }
        for processo in lista.prefix(Int(dimensione) / MemoryLayout<AudioObjectID>.size) {
            guard leggi(processo, kAudioProcessPropertyPID, pid_t(0)) != pid else { continue }
            if (leggi(processo, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0 { return true }
        }
        return false
    }

    /// Tap, private aggregate with just the tap, IOProc started. If a step fails, tears down what it created.
    static func crea(
        _ descrizione: CATapDescription,
        codaIO: DispatchQueue,
        ascolto: AudioObjectPropertyListenerBlock?,
        codaAscolto: DispatchQueue?,
        blocco: (AVAudioFormat) -> AudioDeviceIOBlock
    ) throws -> AggancioSistema {
        var a = AggancioSistema()
        do {
            var tap = AudioObjectID(kAudioObjectUnknown)
            guard AudioHardwareCreateProcessTap(descrizione, &tap) == noErr, tap != kAudioObjectUnknown else {
                throw ErroreSistema.nonDisponibile
            }
            a.tap = tap
            guard var asbd = leggi(a.tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
                  asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0, asbd.mBytesPerFrame > 0 else { throw ErroreSistema.nonDisponibile }
            guard let formato = AVAudioFormat(streamDescription: &asbd) else { throw ErroreSistema.nonDisponibile }
            let descrizioneAggregato: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Staysaid",
                kAudioAggregateDeviceUIDKey: "voce.sistema." + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: descrizione.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
            ]
            var aggregato = AudioObjectID(kAudioObjectUnknown)
            guard AudioHardwareCreateAggregateDevice(descrizioneAggregato as CFDictionary, &aggregato) == noErr,
                  aggregato != kAudioObjectUnknown else { throw ErroreSistema.nonDisponibile }
            a.aggregato = aggregato
            if let ascolto, let codaAscolto {
                a.ascolto = ascolto
                a.codaAscolto = codaAscolto
                var vivo = proprieta(kAudioDevicePropertyDeviceIsAlive)
                a.ascoltoVivo = AudioObjectAddPropertyListenerBlock(a.aggregato, &vivo, codaAscolto, ascolto) == noErr
                var formatoTap = proprieta(kAudioTapPropertyFormat)
                a.ascoltoFormato = AudioObjectAddPropertyListenerBlock(a.tap, &formatoTap, codaAscolto, ascolto) == noErr
            }
            var io: AudioDeviceIOProcID?
            guard AudioDeviceCreateIOProcIDWithBlock(&io, a.aggregato, codaIO, blocco(formato)) == noErr, io != nil else {
                throw ErroreSistema.nonDisponibile
            }
            a.io = io
            guard AudioDeviceStart(a.aggregato, a.io) == noErr else { throw ErroreSistema.nonDisponibile }
            a.avviato = true
            return a
        } catch {
            smonta(a)
            throw ErroreSistema.nonDisponibile
        }
    }

    /// Order: listeners, Stop, DestroyIOProcID, DestroyAggregateDevice, DestroyProcessTap.
    static func smonta(_ a: AggancioSistema) {
        if let ascolto = a.ascolto, let coda = a.codaAscolto {
            if a.ascoltoVivo {
                var vivo = proprieta(kAudioDevicePropertyDeviceIsAlive)
                _ = AudioObjectRemovePropertyListenerBlock(a.aggregato, &vivo, coda, ascolto)
            }
            if a.ascoltoFormato {
                var formatoTap = proprieta(kAudioTapPropertyFormat)
                _ = AudioObjectRemovePropertyListenerBlock(a.tap, &formatoTap, coda, ascolto)
            }
        }
        if a.avviato { _ = AudioDeviceStop(a.aggregato, a.io) }
        if let io = a.io { _ = AudioDeviceDestroyIOProcID(a.aggregato, io) }
        if a.aggregato != kAudioObjectUnknown { _ = AudioHardwareDestroyAggregateDevice(a.aggregato) }
        if a.tap != kAudioObjectUnknown { _ = AudioHardwareDestroyProcessTap(a.tap) }
    }

    fileprivate static func copia(_ lista: UnsafePointer<AudioBufferList>, giro: GiroSistema) -> AVAudioPCMBuffer? {
        let sorgente = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: lista))
        guard giro.bytePerFrame > 0, let primo = sorgente.first else { return nil }
        let frame = Int(primo.mDataByteSize) / giro.bytePerFrame
        guard frame > 0, let copia = AVAudioPCMBuffer(pcmFormat: giro.formato, frameCapacity: AVAudioFrameCount(frame)) else { return nil }
        copia.frameLength = AVAudioFrameCount(frame)
        let destinazione = UnsafeMutableAudioBufferListPointer(copia.mutableAudioBufferList)
        for i in 0..<min(sorgente.count, destinazione.count) {
            guard let s = sorgente[i].mData, let d = destinazione[i].mData else { continue }
            let byte = min(sorgente[i].mDataByteSize, destinazione[i].mDataByteSize)
            memcpy(d, s, Int(byte))
            destinazione[i].mDataByteSize = byte
        }
        return copia
    }
}

// MARK: - Permission test

/// Tap of Staysaid's process only, not muted: true as soon as energy above -50 dBFS arrives.
private final class SondaPermesso: @unchecked Sendable {
    /// -50 dBFS as mean of squares.
    private static let sogliaQuadrati: Float = 1e-5

    private let coda = DispatchQueue(label: "voce.sistema.permesso")
    private let codaIO = DispatchQueue(label: "voce.sistema.permesso.io", qos: .userInteractive)
    let sentito = Atomic<Bool>(false)

    // Only on coda.
    private var aggancio: AggancioSistema?
    private var smontata = false

    func avvia(entro limite: TimeInterval) async -> Bool {
        if case .success = await eseguiEntro(coda, limite, { try self.crea() }) { return true }
        return false
    }

    /// If the queue is stuck the teardown runs when it frees up, after any creation in progress.
    func smonta(entro limite: TimeInterval) async {
        _ = await eseguiEntro(coda, limite) {
            self.smontata = true
            if let a = self.aggancio {
                CoreAudioSistema.smonta(a)
                self.aggancio = nil
            }
        }
    }

    private func crea() throws {
        // Staysaid's audio object appears when it starts playing: the sound has already started, wait for it to show up.
        var oggetto: AudioObjectID?
        for _ in 0..<30 {
            guard !smontata else { throw ErroreSistema.nonDisponibile }
            oggetto = CoreAudioSistema.oggettoProcesso(getpid())
            if oggetto != nil { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard !smontata, let oggetto else { throw ErroreSistema.nonDisponibile }
        let descrizione = CATapDescription(monoMixdownOfProcesses: [oggetto])
        descrizione.isPrivate = true
        descrizione.muteBehavior = .unmuted
        aggancio = try CoreAudioSistema.crea(descrizione, codaIO: codaIO, ascolto: nil, codaAscolto: nil) { formato in
            let float = formato.commonFormat == .pcmFormatFloat32
            return { [weak self] _, ingresso, _, _, _ in
                if float { self?.misura(ingresso) }
            }
        }
    }

    private func misura(_ ingresso: UnsafePointer<AudioBufferList>) {
        var somma: Float = 0
        var quanti = 0
        for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: ingresso)) {
            guard let dati = b.mData else { continue }
            let n = Int(b.mDataByteSize) / MemoryLayout<Float>.size
            let p = dati.assumingMemoryBound(to: Float.self)
            for i in 0..<n { somma += p[i] * p[i] }
            quanti += n
        }
        if quanti > 0, somma / Float(quanti) > Self.sogliaQuadrati { sentito.store(true, ordering: .relaxed) }
    }
}

/// 0.4 s at 440 Hz at low volume, repeated every second until stopped.
private final class SuonoProva: @unchecked Sendable {
    private let motore = AVAudioEngine()
    private let lettore = AVAudioPlayerNode()

    func avvia() -> Bool {
        let uscita = motore.mainMixerNode.outputFormat(forBus: 0)
        guard uscita.sampleRate > 0,
              let formato = AVAudioFormat(standardFormatWithSampleRate: uscita.sampleRate, channels: 1),
              let tono = Self.tono(formato) else { return false }
        motore.attach(lettore)
        motore.connect(lettore, to: motore.mainMixerNode, format: formato)
        motore.prepare()
        do { try motore.start() } catch { return false }
        lettore.scheduleBuffer(tono, at: nil, options: .loops, completionHandler: nil)
        lettore.play()
        return true
    }

    func ferma() {
        lettore.stop()
        motore.stop()
    }

    private static func tono(_ formato: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frequenza = formato.sampleRate
        let totale = Int(frequenza)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: AVAudioFrameCount(totale)),
              let canale = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(totale)
        let suono = Int(frequenza * 0.4)
        let rampa = Double(max(1, Int(frequenza * 0.01)))
        for i in 0..<totale {
            guard i < suono else { canale[i] = 0; continue }
            let inviluppo = min(1, Double(min(i, suono - i)) / rampa)
            canale[i] = Float(0.05 * inviluppo * sin(2 * Double.pi * 440 * Double(i) / frequenza))
        }
        return buffer
    }
}

// MARK: - Logic without Core Audio

/// Clocks and time math. `continuo` also counts the Mac's sleep, `assoluto` doesn't.
enum OrologioSistema {
    static let nanoPerTick: Double = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom)
    }()

    static func secondi(_ ticks: UInt64) -> TimeInterval { Double(ticks) * nanoPerTick / 1e9 }

    static func ticks(_ secondi: TimeInterval) -> UInt64 {
        secondi > 0 ? UInt64((secondi * 1e9 / nanoPerTick).rounded()) : 0
    }

    /// `a - b` in seconds.
    static func differenza(_ a: UInt64, _ b: UInt64) -> TimeInterval {
        a >= b ? secondi(a - b) : -secondi(b - a)
    }

    static func continuo() -> TimeInterval { secondi(mach_continuous_time()) }
    static func assoluto() -> TimeInterval { secondi(mach_absolute_time()) }

    /// Between two checks the continuous clock advanced more than the other: the Mac slept.
    static func haDormito(deltaContinuo: TimeInterval, deltaAssoluto: TimeInterval) -> Bool {
        deltaContinuo - deltaAssoluto > 1
    }

    /// Time of the first sample: `mHostTime` if valid, otherwise arrival minus the buffer duration.
    static func hostPrimoCampione(_ tempo: AudioTimeStamp, arrivo: UInt64, frame: Int, frequenza: Double) -> UInt64 {
        if tempo.mFlags.contains(.hostTimeValid), tempo.mHostTime != 0 { return tempo.mHostTime }
        let durata = frequenza > 0 ? ticks(Double(frame) / frequenza) : 0
        return arrivo > durata ? arrivo - durata : 0
    }

    /// How many of the `quanti` 16 kHz samples starting at `host` fall before `limite`.
    static func campioniEntro(limite: UInt64, host: UInt64, quanti: Int) -> Int {
        let secondi = differenza(limite, host)
        return min(quanti, max(0, Int((secondi * Double(ScrittoreWAV.frequenza)).rounded())))
    }
}

/// Decides when to reattach because another app is playing and nothing arrives. Times in seconds from any clock.
struct GuardianoSistema: Sendable {
    static let soglia: TimeInterval = 1.5
    /// Waits after a reattach that brought no buffers; the last one repeats.
    static let attese: [TimeInterval] = [2, 5, 10, 30]

    private(set) var tentativi = 0
    private var ultimoRiaggancio: TimeInterval?

    /// `altroSuonaDa`: since when another process has held the output open; `agganciatoDa`: end of the last successful reattach.
    mutating func controlla(adesso: TimeInterval, altroSuonaDa: TimeInterval?, ultimoBuffer: TimeInterval?, agganciatoDa: TimeInterval) -> Bool {
        if let r = ultimoRiaggancio, let b = ultimoBuffer, b > r {
            // The reattach worked: start over.
            tentativi = 0
            ultimoRiaggancio = nil
        }
        guard let altro = altroSuonaDa, adesso - altro >= Self.soglia else { return false }
        let segnale = max(ultimoBuffer ?? agganciatoDa, agganciatoDa)
        guard adesso - segnale >= Self.soglia else { return false }
        if tentativi > 0, let r = ultimoRiaggancio, adesso - r < Self.attese[min(tentativi - 1, Self.attese.count - 1)] {
            return false
        }
        tentativi += 1
        ultimoRiaggancio = adesso
        return true
    }
}

/// `muta` after 120 s of wall clock with nothing above -60 dBFS, with or without buffers; rearms at the first sound.
struct MutaSistema: Sendable {
    static let attesa: TimeInterval = 120
    static let soglia = -60.0

    private var ultimoSuono: TimeInterval
    private var scattata = false

    init(inizio: TimeInterval) { ultimoSuono = inizio }

    mutating func campioni(_ campioni: some Collection<Int16>, a t: TimeInterval) {
        guard Self.sopraSoglia(campioni) else { return }
        ultimoSuono = max(ultimoSuono, t)
        scattata = false
    }

    mutating func controlla(adesso: TimeInterval) -> Bool {
        guard !scattata, adesso - ultimoSuono >= Self.attesa else { return false }
        scattata = true
        return true
    }

    static func sopraSoglia(_ campioni: some Collection<Int16>) -> Bool {
        guard !campioni.isEmpty else { return false }
        var somma = 0.0
        for c in campioni {
            let v = Double(c) / 32_768
            somma += v * v
        }
        return RilevatoreSilenzio.decibel(somma / Double(campioni.count)) > soglia
    }
}

/// `persa` if the track stays detached for more than 3 s; `ripresa` at the first buffer afterwards.
struct PerditaSistema: Sendable {
    static let soglia: TimeInterval = 3

    private(set) var da: TimeInterval?
    private(set) var segnalata = false

    mutating func errore(a t: TimeInterval) { if da == nil { da = t } }

    mutating func agganciato() { da = nil }

    mutating func controlla(adesso: TimeInterval) -> Bool {
        guard let da, !segnalata, adesso - da > Self.soglia else { return false }
        segnalata = true
        return true
    }

    mutating func buffer() -> Bool {
        guard segnalata else { return false }
        segnalata = false
        return true
    }
}

/// From any PCM format to 16 kHz mono 16-bit. Use from a single queue.
final class ConvertitoreSistema {
    let formatoIngresso: AVAudioFormat
    private let convertitore: AVAudioConverter
    private let uscita: AVAudioPCMBuffer
    private var finito = false

    init?(da formato: AVAudioFormat) {
        guard let formatoUscita = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(ScrittoreWAV.frequenza), channels: 1, interleaved: true),
              let convertitore = AVAudioConverter(from: formato, to: formatoUscita),
              let uscita = AVAudioPCMBuffer(pcmFormat: formatoUscita, frameCapacity: 4_096) else { return nil }
        convertitore.downmix = true
        formatoIngresso = formato
        self.convertitore = convertitore
        self.uscita = uscita
    }

    func converti(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard !finito else { return [] }
        return esegui(FornituraSistema(buffer))
    }

    /// Closes the stream and returns what the converter still holds. Converts no more afterwards.
    func svuota() -> [Int16] {
        guard !finito else { return [] }
        finito = true
        return esegui(FornituraSistema(nil))
    }

    private func esegui(_ fornitura: FornituraSistema) -> [Int16] {
        var risultato: [Int16] = []
        for _ in 0..<1_024 {
            var errore: NSError?
            let esito = convertitore.convert(to: uscita, error: &errore) { _, statoIngresso in
                if let b = fornitura.prendi() {
                    statoIngresso.pointee = .haveData
                    return b
                }
                statoIngresso.pointee = fornitura.fineFlusso ? .endOfStream : .noDataNow
                return nil
            }
            if uscita.frameLength > 0, let canale = uscita.int16ChannelData?[0] {
                risultato.append(contentsOf: UnsafeBufferPointer(start: canale, count: Int(uscita.frameLength)))
            }
            if esito == .error { registroSistema.error("conversione della traccia di sistema fallita") }
            if esito != .haveData { break }
        }
        return risultato
    }
}

/// Converter input: the buffer is handed over only once. Used by a single queue.
private final class FornituraSistema: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    let fineFlusso: Bool

    init(_ buffer: AVAudioPCMBuffer?) {
        self.buffer = buffer
        fineFlusso = buffer == nil
    }

    func prendi() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

// MARK: - Waits with a timeout

/// Runs `lavoro` on `coda`. If it doesn't finish within `limite`, answers `nonDisponibile` without waiting for it.
private func eseguiEntro<T: Sendable>(_ coda: DispatchQueue, _ limite: TimeInterval, _ lavoro: @escaping @Sendable () throws -> T) async -> Result<T, any Error> {
    await withCheckedContinuation { (continuazione: CheckedContinuation<Result<T, any Error>, Never>) in
        let unica = RipresaSistema(continuazione)
        coda.async { unica.riprendi(Result { try lavoro() }) }
        DispatchQueue.global().asyncAfter(deadline: .now() + limite) {
            unica.riprendi(.failure(ErroreSistema.nonDisponibile))
        }
    }
}

private final class RipresaSistema<T: Sendable>: Sendable {
    private let continuazione: Mutex<CheckedContinuation<T, Never>?>

    init(_ continuazione: CheckedContinuation<T, Never>) { self.continuazione = Mutex(continuazione) }

    func riprendi(_ valore: T) {
        let c = continuazione.withLock { c in
            let presa = c
            c = nil
            return presa
        }
        c?.resume(returning: valore)
    }
}

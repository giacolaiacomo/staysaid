import AVFoundation
import Foundation
import os
import Synchronization

/// Traccia del microfono di una riunione: microfono predefinito → WAV 16 kHz mono allineato a `origine`.
/// Dopo `avvia` non si arrende: a ogni cambio di dispositivo, risveglio o silenzio del motore riaggancia finché arriva `ferma`.
public actor RegistratoreRiunioneMicrofono: RegistratoreTraccia {
    private enum Stato {
        case ferma
        case avvio(Int, SessioneRiunioneMicrofono?)
        case registra(SessioneRiunioneMicrofono)
    }

    private var stato: Stato = .ferma
    private var ultimoAvvio = 0
    private let muto: InterruttoreMuto
    private let controllo: ControlloTracce

    public init(muto: InterruttoreMuto = InterruttoreMuto(), controllo: ControlloTracce = ControlloTracce()) {
        self.muto = muto
        self.controllo = controllo
    }

    public func avvia(su file: URL, origine: OrigineTempo, suEvento: @escaping @Sendable (EventoTraccia) -> Void) async throws {
        guard case .ferma = stato else { throw ErroreRegistratore.giaInCorso }
        // Lo stato cambia prima del primo await: un secondo avvia rientrante trova giaInCorso.
        ultimoAvvio += 1
        let id = ultimoAvvio
        stato = .avvio(id, nil)
        do {
            try await Self.verificaPermesso()
            guard inAvvio(id) else { throw ErroreRegistratore.nonInCorso }
            let sessione = try SessioneRiunioneMicrofono(file: file, origine: origine, muto: muto, controllo: controllo,
                                                    suEvento: suEvento)
            stato = .avvio(id, sessione)
            try await sessione.avvia(entro: 3)
            // Fermata mentre partiva: il file l'ha già chiuso ferma.
            guard inAvvio(id) else { return }
            stato = .registra(sessione)
        } catch {
            if inAvvio(id) { stato = .ferma }
            throw error
        }
    }

    public func ferma(a host: UInt64) async -> TimeInterval {
        switch stato {
        case .ferma:
            return 0
        case .avvio(_, nil):
            stato = .ferma
            return 0
        case .avvio(_, let sessione?), .registra(let sessione):
            stato = .ferma
            return await sessione.ferma(a: host)
        }
    }

    private func inAvvio(_ id: Int) -> Bool {
        if case .avvio(let corrente, _) = stato { return corrente == id }
        return false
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

private let registroRiunioneMicrofono = Logger(subsystem: "voce", category: "riunione-microfono")

// MARK: - Guardiano

/// Decide quando riagganciare il microfono e quando segnalare `persa` e `ripresa`. Il tempo arriva da fuori
/// (secondi su un orologio che conta anche il sonno), così si prova senza dispositivo.
struct GuardianoMicrofonoRiunione: Equatable, Sendable {
    static let intervallo: TimeInterval = 0.5
    /// Senza buffer per tanto, anche senza notifica, il motore si considera fermo.
    static let senzaBuffer: TimeInterval = 1.5
    /// Un riaggancio che non porta audio entro tanto diventa `persa`.
    static let attesaPersa: TimeInterval = 3

    enum Tentativo: Equatable, Sendable { case inCorso, riuscito, fallito }

    struct Decisione: Equatable, Sendable {
        var riaggancia = false
        /// La coda del motore non ha risposto: il tentativo nuovo va su una coda nuova.
        var codaNuova = false
        var eventi: [EventoTraccia] = []
    }

    private(set) var tentativo: Tentativo = .riuscito
    private(set) var ultimoLancio: TimeInterval
    /// Ultimo buffer o lancio dell'ultimo tentativo, il più recente.
    private(set) var ultimoSegno: TimeInterval
    private(set) var inizioBuco: TimeInterval?
    private(set) var persa = false

    /// `t`: lancio del primo motore, già partito.
    init(avviatoA t: TimeInterval) {
        ultimoLancio = t
        ultimoSegno = t
    }

    /// Un buffer arrivato a `t`. Quelli di prima dell'ultimo lancio sono del motore sostituito e non contano.
    mutating func buffer(a t: TimeInterval) -> [EventoTraccia] {
        guard t >= ultimoLancio else { return [] }
        ultimoSegno = max(ultimoSegno, t)
        inizioBuco = nil
        tentativo = .riuscito
        guard persa else { return [] }
        persa = false
        return [.ripresa]
    }

    /// Esito dell'ultimo tentativo lanciato (chi chiama scarta quelli dei tentativi superati).
    mutating func esito(riuscito: Bool) {
        guard tentativo == .inCorso else { return }
        tentativo = riuscito ? .riuscito : .fallito
    }

    /// Notifica di cambio dispositivo dal motore corrente. Durante un tentativo non si fa niente:
    /// se il motore nuovo resta muto ci pensa `controlla`.
    mutating func cambioDispositivo(a t: TimeInterval) -> Decisione {
        guard tentativo != .inCorso else { return Decisione() }
        return riaggancia(a: t, codaNuova: false)
    }

    /// Ogni `intervallo`.
    mutating func controlla(a t: TimeInterval) -> Decisione {
        var decisione = Decisione()
        if tentativo == .fallito || t - ultimoSegno >= Self.senzaBuffer {
            decisione = riaggancia(a: t, codaNuova: tentativo == .inCorso)
        }
        if let inizio = inizioBuco, !persa, t - inizio >= Self.attesaPersa {
            persa = true
            decisione.eventi.append(.persa)
        }
        return decisione
    }

    /// Il tentativo è partito davvero a `t`, dopo il cambio di generazione.
    mutating func lanciato(a t: TimeInterval) {
        ultimoLancio = max(ultimoLancio, t)
        ultimoSegno = max(ultimoSegno, t)
    }

    private mutating func riaggancia(a t: TimeInterval, codaNuova: Bool) -> Decisione {
        if inizioBuco == nil { inizioBuco = t }
        tentativo = .inCorso
        ultimoLancio = t
        ultimoSegno = t
        return Decisione(riaggancia: true, codaNuova: codaNuova)
    }
}

// MARK: - Tempo e taglio

enum TempoMicrofonoRiunione {
    private static let nanoPerTick: Double = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom)
    }()

    static func secondi(_ ticks: UInt64) -> TimeInterval { Double(ticks) * nanoPerTick / 1e9 }

    static func ticks(_ secondi: TimeInterval) -> UInt64 { secondi > 0 ? UInt64(secondi * 1e9 / nanoPerTick) : 0 }

    /// Orologio del guardiano: conta anche il sonno, così al risveglio il buco si vede subito.
    static func adesso() -> TimeInterval { secondi(mach_continuous_time()) }

    /// Istante host del primo campione; se il motore non lo dà, arrivo meno la durata del buffer.
    static func hostPrimoCampione(_ quando: AVAudioTime, frame: AVAudioFrameCount, frequenza: Double) -> UInt64 {
        if quando.isHostTimeValid { return quando.hostTime }
        let adesso = mach_absolute_time()
        let durata = frequenza > 0 ? ticks(Double(frame) / frequenza) : 0
        return adesso > durata ? adesso - durata : 0
    }

    /// Quanti campioni del pezzo passare a `ScrittoreAllineato` perché nulla finisca oltre `limite`
    /// (in campioni dall'origine). Rifà il suo piazzamento: silenzio fino ad `atteso`, taglio in testa, o in coda a `scritti`.
    static func campioniDaPassare(scritti: Int, atteso: Int, quanti: Int, limite: Int) -> Int {
        let margine = campioni(ScrittoreAllineato.tolleranza)
        let scarto = atteso - scritti
        if scarto > margine {
            return min(quanti, max(0, limite - atteso))
        }
        if scarto < -margine {
            let taglio = -scarto
            guard quanti > taglio else { return quanti }
            return taglio + min(quanti - taglio, max(0, limite - scritti))
        }
        return min(quanti, max(0, limite - scritti))
    }

    /// Stesso arrotondamento di `ScrittoreAllineato`.
    static func campioni(_ secondi: TimeInterval) -> Int { Int((secondi * Double(ScrittoreWAV.frequenza)).rounded()) }
}

// MARK: - Convertitore

/// Da qualsiasi formato del microfono a 16 kHz mono Int16, con l'istante host del primo campione di ogni pezzo.
/// L'uscita può essere in ritardo di pochi millisecondi sull'ingresso: lo scrittore allineato la tollera. Una sola coda.
final class ConvertitoreMicrofonoRiunione {
    let formatoUscita: AVAudioFormat
    private var convertitore: AVAudioConverter?
    /// Istante dopo l'ultimo campione consegnato: serve al resto che esce a fine flusso.
    private var prossimoHost: UInt64?

    init?() {
        guard let formato = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(ScrittoreWAV.frequenza), channels: 1, interleaved: true) else {
            return nil
        }
        formatoUscita = formato
    }

    func converti(_ buffer: AVAudioPCMBuffer, host: UInt64, consegna: (UnsafeBufferPointer<Int16>, UInt64) -> Void) {
        if let attuale = convertitore, attuale.inputFormat != buffer.format { svuota(consegna: consegna) }
        if convertitore == nil {
            let nuovo = AVAudioConverter(from: buffer.format, to: formatoUscita)
            nuovo?.downmix = true
            convertitore = nuovo
            if nuovo == nil { registroRiunioneMicrofono.error("formato del microfono non convertibile") }
        }
        guard let conv = convertitore else { return }
        esegui(conv, FornituraMicrofonoRiunione(buffer), host: host, consegna)
    }

    /// Chiude il flusso, consegna ciò che il convertitore tiene ancora e lo butta: il prossimo buffer ne crea uno nuovo.
    func svuota(consegna: (UnsafeBufferPointer<Int16>, UInt64) -> Void) {
        guard let conv = convertitore else { return }
        convertitore = nil
        esegui(conv, FornituraMicrofonoRiunione(nil), host: prossimoHost ?? mach_absolute_time(), consegna)
        prossimoHost = nil
    }

    private func esegui(_ conv: AVAudioConverter, _ fornitura: FornituraMicrofonoRiunione, host: UInt64, _ consegna: (UnsafeBufferPointer<Int16>, UInt64) -> Void) {
        let capacita = AVAudioFrameCount(Double(fornitura.frame) * formatoUscita.sampleRate / conv.inputFormat.sampleRate) + 1024
        var istante = host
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
            if uscita.frameLength > 0, let canale = uscita.int16ChannelData?[0] {
                let n = Int(uscita.frameLength)
                consegna(UnsafeBufferPointer(start: canale, count: n), istante)
                istante &+= TempoMicrofonoRiunione.ticks(Double(n) / formatoUscita.sampleRate)
                prossimoHost = istante
            }
            if esito == .error { registroRiunioneMicrofono.error("conversione audio fallita") }
            if esito != .haveData { return }
        }
    }
}

/// Ingresso del convertitore: il buffer si consegna una volta sola. Usata da una sola coda.
private final class FornituraMicrofonoRiunione: @unchecked Sendable {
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

// MARK: - Motore

/// Un motore e la sua coda. Se una chiamata di sistema resta bloccata qui, la sessione abbandona il banco
/// e ne apre uno nuovo; il blocco di smontaggio accodato girerà quando la coda si sblocca.
private final class BancoMotore: @unchecked Sendable {
    let coda = DispatchQueue(label: "voce.riunione.microfono.motore")

    // Solo su coda.
    private var motore: AVAudioEngine?
    private var osservatore: (any NSObjectProtocol)?

    /// Smonta il motore precedente del banco e ne avvia uno nuovo sul microfono predefinito.
    func aggancia(ricevi: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void, cambio: @escaping @Sendable () -> Void) throws {
        smonta()
        let nuovo = AVAudioEngine()
        Microfoni.applica(a: nuovo)
        let ingresso = nuovo.inputNode
        let formato = ingresso.outputFormat(forBus: 0)
        guard formato.sampleRate > 0, formato.channelCount > 0 else { throw ErroreRegistratore.nessunMicrofono }
        ingresso.installTap(onBus: 0, bufferSize: 4096, format: formato) { buffer, quando in ricevi(buffer, quando) }
        let oss = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nuovo, queue: nil) { _ in cambio() }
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

    func smonta() {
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
}

// MARK: - Sessione

/// Una registrazione. Tre code, ogni proprietà toccata da una sola, da qui `@unchecked Sendable`:
/// `codaControllo` (guardiano e generazioni, mai chiamate di sistema), la coda del banco corrente (motore),
/// `codaScrittura` (convertitore e file). Il thread audio legge solo gli atomici.
private final class SessioneRiunioneMicrofono: @unchecked Sendable {
    private static let massimoCodeAbbandonate = 4

    private let codaControllo = DispatchQueue(label: "voce.riunione.microfono.controllo")
    private let codaScrittura = DispatchQueue(label: "voce.riunione.microfono.scrittura")
    private let codaEventi = DispatchQueue(label: "voce.riunione.microfono.eventi")

    /// Generazione del motore i cui buffer si accettano; 0 a sessione chiusa.
    private let generazioneAttiva = Atomic<Int>(0)
    /// `mach_continuous_time` dell'ultimo buffer accettato.
    private let ultimoArrivo = Atomic<UInt64>(0)
    /// Istante host di `ferma`; 0 finché non arriva.
    private let fineHost = Atomic<UInt64>(0)

    private let file: URL
    private let origine: OrigineTempo
    private let muto: InterruttoreMuto
    private let controllo: ControlloTracce
    private let suEvento: @Sendable (EventoTraccia) -> Void

    // Solo su codaControllo.
    private var banco = BancoMotore()
    private var generazione = 0
    private var guardiano = GuardianoMicrofonoRiunione(avviatoA: 0)
    private var avviata = false
    private var finita = false
    private var arrivoVisto: UInt64 = 0
    private var codeAbbandonate = 0
    private var timer: (any DispatchSourceTimer)?

    // Solo su codaScrittura.
    private let scrittore: ScrittoreAllineato
    private let convertitore: ConvertitoreMicrofonoRiunione
    private var generazioneScrittura = 0
    private var chiusa = false
    private var scritturaFallitaSegnalata = false

    init(file: URL, origine: OrigineTempo, muto: InterruttoreMuto, controllo: ControlloTracce,
         suEvento: @escaping @Sendable (EventoTraccia) -> Void) throws {
        guard let convertitore = ConvertitoreMicrofonoRiunione() else { throw ErroreRegistratore.nessunMicrofono }
        self.convertitore = convertitore
        scrittore = try ScrittoreAllineato(url: file, origine: origine)
        self.file = file
        self.origine = origine
        self.muto = muto
        self.controllo = controllo
        self.suEvento = suEvento
    }

    // MARK: Avvio e arresto

    func avvia(entro limite: TimeInterval) async throws {
        let (gen, banco) = await sulControllo { () -> (Int, BancoMotore) in
            self.generazione += 1
            self.generazioneAttiva.store(self.generazione, ordering: .sequentiallyConsistent)
            return (self.generazione, self.banco)
        }
        do {
            try await Self.esegui(su: banco.coda, entro: limite) { try self.aggancia(banco, generazione: gen) }
        } catch {
            abbandona()
            throw ErroreRegistratore.nessunMicrofono
        }
        await sulControllo { self.partiGuardiano() }
    }

    /// Ferma il motore (al più 2 s di attesa), svuota coda e convertitore, scarta oltre `host`, riempie fino a `host`, chiude.
    func ferma(a host: UInt64) async -> TimeInterval {
        fineHost.store(max(host, 1), ordering: .sequentiallyConsistent)
        let banco = await sulControllo { () -> BancoMotore in
            self.finita = true
            self.timer?.cancel()
            self.timer = nil
            return self.banco
        }
        // Se la coda del motore è bloccata si chiude il file lo stesso: lo smontaggio girerà quando si sblocca.
        _ = try? await Self.esegui(su: banco.coda, entro: 2) { banco.smonta() }
        generazioneAttiva.store(0, ordering: .sequentiallyConsistent)
        // La coda è seriale: questo blocco gira dopo tutti i buffer già consegnati.
        return await withCheckedContinuation { continuazione in
            codaScrittura.async { continuazione.resume(returning: self.chiudi(a: host)) }
        }
    }

    /// Avvio fallito o scaduto: niente più audio, file chiuso e cancellato (salvo che lo stia chiudendo `ferma`).
    private func abbandona() {
        generazioneAttiva.store(0, ordering: .sequentiallyConsistent)
        codaControllo.async {
            self.finita = true
            self.timer?.cancel()
            self.timer = nil
            let b = self.banco
            b.coda.async { b.smonta() }
        }
        codaScrittura.async {
            guard !self.chiusa, self.fineHost.load(ordering: .sequentiallyConsistent) == 0 else { return }
            self.chiusa = true
            try? self.scrittore.chiudi(a: self.origine.host)
            try? FileManager.default.removeItem(at: self.file)
        }
    }

    // MARK: Controllo (codaControllo)

    private func partiGuardiano() {
        guard !finita else { return }
        // Il conto del silenzio parte a motore avviato, non dalla richiesta: un avvio lento non fa scattare un riaggancio.
        guardiano = GuardianoMicrofonoRiunione(avviatoA: TempoMicrofonoRiunione.adesso())
        avviata = true
        let t = DispatchSource.makeTimerSource(queue: codaControllo)
        let passo = GuardianoMicrofonoRiunione.intervallo
        t.schedule(deadline: .now() + passo, repeating: passo, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.controlla() }
        timer = t
        t.resume()
    }

    /// Il timer usa l'orologio che si ferma col Mac: al risveglio riparte e il guardiano vede il buco.
    private func controlla() {
        guard avviata, !finita else { return }
        let arrivo = ultimoArrivo.load(ordering: .acquiring)
        if arrivo > arrivoVisto {
            arrivoVisto = arrivo
            emetti(guardiano.buffer(a: TempoMicrofonoRiunione.secondi(arrivo)))
        }
        applica(guardiano.controlla(a: TempoMicrofonoRiunione.adesso()))
    }

    private func cambioDispositivo(generazione gen: Int) {
        guard avviata, !finita, gen == generazione else { return }
        applica(guardiano.cambioDispositivo(a: TempoMicrofonoRiunione.adesso()))
    }

    private func esitoTentativo(_ gen: Int, riuscito: Bool) {
        guard avviata, !finita, gen == generazione else { return }
        guardiano.esito(riuscito: riuscito)
        if riuscito { registroRiunioneMicrofono.info("microfono riagganciato") }
    }

    private func applica(_ decisione: GuardianoMicrofonoRiunione.Decisione) {
        emetti(decisione.eventi)
        if decisione.riaggancia { lancia(codaNuova: decisione.codaNuova) }
    }

    private func lancia(codaNuova: Bool) {
        generazione += 1
        let gen = generazione
        // Da qui il motore vecchio non consegna più niente.
        generazioneAttiva.store(gen, ordering: .sequentiallyConsistent)
        if codaNuova {
            if codeAbbandonate < Self.massimoCodeAbbandonate {
                let vecchio = banco
                codeAbbandonate += 1
                vecchio.coda.async {
                    vecchio.smonta()
                    self.codaControllo.async { self.codeAbbandonate -= 1 }
                }
                banco = BancoMotore()
                registroRiunioneMicrofono.error("coda del motore bloccata, se ne usa una nuova")
            } else {
                // Troppe code ancora bloccate: il tentativo aspetta in fila invece di occupare altri thread.
                registroRiunioneMicrofono.error("code del motore bloccate, tentativo in fila")
            }
        }
        guardiano.lanciato(a: TempoMicrofonoRiunione.adesso())
        let b = banco
        b.coda.async {
            let riuscito: Bool
            do {
                try self.aggancia(b, generazione: gen)
                riuscito = true
            } catch {
                riuscito = false
            }
            self.codaControllo.async { self.esitoTentativo(gen, riuscito: riuscito) }
        }
    }

    // MARK: Motore (coda del banco)

    private func aggancia(_ banco: BancoMotore, generazione gen: Int) throws {
        // Tentativo già superato: non si tocca il motore, ci pensa quello nuovo.
        guard generazioneAttiva.load(ordering: .sequentiallyConsistent) == gen else { throw ErroreRegistratore.nessunMicrofono }
        try banco.aggancia(
            ricevi: { [weak self] buffer, quando in self?.ricevi(buffer, quando: quando, generazione: gen) },
            cambio: { [weak self] in
                guard let self else { return }
                self.codaControllo.async { self.cambioDispositivo(generazione: gen) }
            })
    }

    // MARK: Callback audio

    /// Thread audio: niente disco, niente lock, niente attese. Copia il buffer e lo passa alla coda di scrittura.
    private func ricevi(_ buffer: AVAudioPCMBuffer, quando: AVAudioTime, generazione gen: Int) {
        // L'orologio si legge prima della generazione: un buffer vecchio che passa il controllo ha un arrivo
        // precedente al lancio del motore nuovo, e il guardiano lo ignora.
        let arrivo = mach_continuous_time()
        guard generazioneAttiva.load(ordering: .sequentiallyConsistent) == gen, let copia = Self.copia(buffer) else { return }
        let host = TempoMicrofonoRiunione.hostPrimoCampione(quando, frame: buffer.frameLength, frequenza: buffer.format.sampleRate)
        registraArrivo(arrivo)
        let pacchetto = PacchettoMicrofonoRiunione(buffer: copia, generazione: gen, host: host)
        codaScrittura.async { self.scrivi(pacchetto) }
    }

    private func registraArrivo(_ arrivo: UInt64) {
        var attuale = ultimoArrivo.load(ordering: .relaxed)
        while arrivo > attuale {
            let (fatto, originale) = ultimoArrivo.compareExchange(expected: attuale, desired: arrivo, ordering: .releasing)
            if fatto { return }
            attuale = originale
        }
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

    private func scrivi(_ pacchetto: PacchettoMicrofonoRiunione) {
        // Mai un buffer di un motore vecchio dopo quelli del nuovo.
        guard !chiusa, pacchetto.generazione >= generazioneScrittura else { return }
        if pacchetto.generazione != generazioneScrittura {
            // Motore nuovo: il resto del convertitore vecchio va scritto prima di cambiarlo.
            convertitore.svuota { campioni, host in self.consegna(campioni, host: host) }
            generazioneScrittura = pacchetto.generazione
        }
        convertitore.converti(pacchetto.buffer, host: pacchetto.host) { campioni, host in self.consegna(campioni, host: host) }
    }

    private func consegna(_ campioni: UnsafeBufferPointer<Int16>, host: UInt64) {
        var pezzo = campioni
        let fine = fineHost.load(ordering: .sequentiallyConsistent)
        if fine != 0 {
            let n = TempoMicrofonoRiunione.campioniDaPassare(
                scritti: TempoMicrofonoRiunione.campioni(scrittore.durata),
                atteso: TempoMicrofonoRiunione.campioni(origine.secondi(a: host)),
                quanti: campioni.count,
                limite: TempoMicrofonoRiunione.campioni(origine.secondi(a: fine)))
            guard n > 0 else { return }
            pezzo = UnsafeBufferPointer(rebasing: campioni[..<n])
        }
        do {
            if muto.inMuto || controllo.inPausa {
                // In muto nella chiamata o in pausa: la voce non arriva mai al disco, il tempo si'.
                try [Int16](repeating: 0, count: pezzo.count).withUnsafeBufferPointer { try scrittore.scrivi($0, host: host) }
                controllo.misura([0], traccia: .microfono)
                if muto.inMuto, !controllo.inPausa { controllo.misuraInMuto(pezzo) }
            } else {
                try scrittore.scrivi(pezzo, host: host)
                controllo.misura(pezzo, traccia: .microfono)
            }
        } catch {
            segnalaScritturaFallita()
        }
    }

    private func chiudi(a host: UInt64) -> TimeInterval {
        guard !chiusa else { return scrittore.durata }
        convertitore.svuota { campioni, h in self.consegna(campioni, host: h) }
        chiusa = true
        do { try scrittore.chiudi(a: host) } catch { segnalaScritturaFallita() }
        return scrittore.durata
    }

    /// Una volta sola; le scritture seguenti si ritentano lo stesso.
    private func segnalaScritturaFallita() {
        guard !scritturaFallitaSegnalata else { return }
        scritturaFallitaSegnalata = true
        registroRiunioneMicrofono.error("scrittura del file audio fallita")
        emetti(.scritturaFallita)
    }

    // MARK: Eventi e attese

    private func emetti(_ eventi: [EventoTraccia]) {
        for evento in eventi { emetti(evento) }
    }

    private func emetti(_ evento: EventoTraccia) {
        let suEvento = suEvento
        codaEventi.async { suEvento(evento) }
    }

    /// `codaControllo` non fa chiamate di sistema: l'attesa è sempre breve.
    private func sulControllo<T: Sendable>(_ lavoro: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuazione in
            codaControllo.async { continuazione.resume(returning: lavoro()) }
        }
    }

    /// Esegue `lavoro` su `coda`. Se non finisce entro `limite` riprende con `nessunMicrofono` senza aspettarlo.
    private static func esegui<T: Sendable>(su coda: DispatchQueue, entro limite: TimeInterval, _ lavoro: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuazione in
            let unica = RipresaMicrofonoRiunione(continuazione)
            coda.async { unica.riprendi(Result { try lavoro() }) }
            DispatchQueue.global().asyncAfter(deadline: .now() + limite) {
                unica.riprendi(.failure(ErroreRegistratore.nessunMicrofono))
            }
        }
    }
}

/// Buffer copiato dalla callback; passa a una sola coda, che ne diventa l'unica proprietaria.
private struct PacchettoMicrofonoRiunione: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let generazione: Int
    let host: UInt64
}

private final class RipresaMicrofonoRiunione<T: Sendable>: Sendable {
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

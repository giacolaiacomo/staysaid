import AppKit
import CoreGraphics
import Foundation
import os

/// `altro`: un altro tasto della tastiera. `puntatore`: clic o rotella.
public enum EventoTasto: Equatable, Sendable { case commandDestroGiu, commandDestroGiuConMaiuscole, commandDestroSu, altro, puntatore, esc }
/// `premuto`: il tasto e' sceso da solo. `tocco`: rilasciato subito. `tenuta`: rilasciato dopo averlo tenuto.
/// `disturbo`: mentre era giu' e' arrivato un altro tasto, quindi era una scorciatoia e non una dettatura.
public enum AzioneTasto: Equatable, Sendable { case premuto, tocco, tenuta, disturbo, annulla, ripeti }

/// Il tasto della dettatura: un modificatore, riconosciuto dal codice e dal suo bit nei flag dell'evento.
public enum TastoDettatura: String, CaseIterable, Sendable, Identifiable {
    case commandDestro, optionDestro, controlDestro, fn
    public var id: Self { self }

    var codice: Int64 {
        switch self {
        case .commandDestro: 54
        case .optionDestro: 61
        case .controlDestro: 62
        case .fn: 63
        }
    }

    /// Bit del dispositivo nei flag; per Fn il flag e' quello pubblico.
    var bit: UInt64 {
        switch self {
        case .commandDestro: 0x10
        case .optionDestro: 0x40
        case .controlDestro: 0x2000
        case .fn: CGEventFlags.maskSecondaryFn.rawValue
        }
    }
}

/// Decide, senza eventi veri, quando Command destro e' stato toccato da solo.
public struct MacchinaTasto: Sendable {
    public var annullaAttivo = false
    /// Oltre questa durata la pressione non e' piu' un tocco.
    static let durataMassima: TimeInterval = 0.4

    private var premuto = false
    private var inizio: TimeInterval = 0
    private var disturbato = false
    /// Il tasto e' sceso con Maiuscole gia' giu': un tocco cosi' rimette l'ultima dettatura, non ne comincia una.
    private var conMaiuscole = false

    public init() {}

    public mutating func ricevi(_ evento: EventoTasto, al tempo: TimeInterval) -> AzioneTasto? {
        switch evento {
        case .commandDestroGiu:
            premuto = true
            inizio = tempo
            disturbato = false
            conMaiuscole = false
            return .premuto
        case .commandDestroGiuConMaiuscole:
            premuto = true
            inizio = tempo
            disturbato = false
            conMaiuscole = true
            return nil
        case .commandDestroSu:
            defer { premuto = false; disturbato = false; conMaiuscole = false }
            guard premuto, !disturbato else { return nil }
            if conMaiuscole { return tempo - inizio <= Self.durataMassima ? .ripeti : nil }
            return tempo - inizio <= Self.durataMassima ? .tocco : .tenuta
        case .altro:
            guard premuto, !disturbato else { return nil }
            disturbato = true
            return .disturbo
        case .puntatore:
            // Clic e rotella contano come scorciatoia solo all'inizio: chi tiene il tasto per dettare puo' scorrere.
            guard premuto, !disturbato, tempo - inizio <= Self.durataMassima else { return nil }
            disturbato = true
            return .disturbo
        case .esc:
            let primo = premuto && !disturbato
            if premuto { disturbato = true }
            return annullaAttivo ? .annulla : (primo ? .disturbo : nil)
        }
    }
}

// MARK: - Tap di sistema

private let codiceEsc: Int64 = 53
/// I bit di dispositivo dei due tasti Maiuscole.
private let bitMaiuscole: UInt64 = 0x06
/// Tutti i bit di dispositivo dei modificatori (Control, Maiuscole, Command, Option, destri e sinistri) piu' Fn.
private let bitModificatori: UInt64 = 0x207F | CGEventFlags.maskSecondaryFn.rawValue

private func bit(_ tipo: CGEventType) -> CGEventMask { CGEventMask(1) << CGEventMask(tipo.rawValue) }

private let callbackTap: CGEventTapCallBack = { _, tipo, evento, info in
    guard let info else { return Unmanaged.passUnretained(evento) }
    let canale = Unmanaged<CanaleTap>.fromOpaque(info).takeUnretainedValue()
    return canale.gestisci(tipo, evento)
}

/// Stato condiviso tra thread del tap, supervisione e MainActor.
private final class Condiviso: @unchecked Sendable {
    let macchina = OSAllocatedUnfairLock(initialState: MacchinaTasto())
    let tasto = OSAllocatedUnfairLock(initialState: TastoDettatura.commandDestro)
    let invia = OSAllocatedUnfairLock<(@Sendable (AzioneTasto) -> Void)?>(initialState: nil)
}

/// Un tap con il suo thread e il suo run loop. Si crea, si ferma, non si riusa.
private final class CanaleTap: @unchecked Sendable {
    private struct Interno {
        var porta: CFMachPort?
        var runLoop: CFRunLoop?
        var fermato = false
        var vivo = false
    }

    private let condiviso: Condiviso
    private let interno = OSAllocatedUnfairLock(uncheckedState: Interno())
    private let finito = DispatchSemaphore(value: 0)

    init(condiviso: Condiviso) { self.condiviso = condiviso }

    /// Falso se il tap non si crea (manca Accessibilita').
    func avvia() -> Bool {
        let pronto = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in corpo(pronto) }
        thread.name = "voce.tasto"
        thread.qualityOfService = .userInteractive
        thread.start()
        pronto.wait()
        return interno.withLockUnchecked { $0.vivo }
    }

    private func corpo(_ pronto: DispatchSemaphore) {
        let maschera = bit(.flagsChanged) | bit(.keyDown) | bit(.leftMouseDown) | bit(.rightMouseDown)
            | bit(.otherMouseDown) | bit(.scrollWheel)
        guard let porta = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: maschera, callback: callbackTap,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            finito.signal()
            pronto.signal()
            return
        }
        let sorgente = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, porta, 0)
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, sorgente, .commonModes)
        CGEvent.tapEnable(tap: porta, enable: true)
        interno.withLockUnchecked { $0.porta = porta; $0.runLoop = runLoop; $0.vivo = true }
        pronto.signal()

        // A giri brevi: se ferma() arriva prima che il loop giri, il flag basta comunque.
        while !interno.withLockUnchecked({ $0.fermato }) {
            CFRunLoopRunInMode(.defaultMode, 1, false)
        }

        CGEvent.tapEnable(tap: porta, enable: false)
        CFRunLoopRemoveSource(runLoop, sorgente, .commonModes)
        CFMachPortInvalidate(porta)
        interno.withLockUnchecked { $0.vivo = false; $0.porta = nil; $0.runLoop = nil }
        finito.signal()
    }

    func ferma() {
        let (rl, vivo) = interno.withLockUnchecked { stato -> (CFRunLoop?, Bool) in
            stato.fermato = true
            return (stato.runLoop, stato.vivo)
        }
        if let rl { CFRunLoopStop(rl) }
        if vivo { _ = finito.wait(timeout: .now() + 2) }
    }

    /// Vero se il tap esiste ed e' acceso.
    func sano() -> Bool {
        guard let porta = interno.withLockUnchecked({ $0.vivo ? $0.porta : nil }) else { return false }
        return CGEvent.tapIsEnabled(tap: porta)
    }

    func riattiva() {
        guard let porta = interno.withLockUnchecked({ $0.porta }) else { return }
        CGEvent.tapEnable(tap: porta, enable: true)
    }

    /// Gira sul thread del tap: solo macchina a stati e invio, niente altro.
    func gestisci(_ tipo: CGEventType, _ evento: CGEvent) -> Unmanaged<CGEvent>? {
        let passa = Unmanaged.passUnretained(evento)
        if tipo == .tapDisabledByTimeout || tipo == .tapDisabledByUserInput {
            riattiva()
            return passa
        }
        guard let tradotto = traduci(tipo, evento) else { return passa }
        let azione = condiviso.macchina.withLock { $0.ricevi(tradotto, al: ProcessInfo.processInfo.systemUptime) }
        if let azione {
            if let invia = condiviso.invia.withLock({ $0 }) { invia(azione) }
            if tradotto == .esc, azione == .annulla { return nil }
        }
        return passa
    }

    private func traduci(_ tipo: CGEventType, _ evento: CGEvent) -> EventoTasto? {
        switch tipo {
        case .flagsChanged:
            // I nomi degli eventi dicono «Command destro», ma valgono per il tasto scelto.
            let tasto = condiviso.tasto.withLock { $0 }
            guard evento.getIntegerValueField(.keyboardEventKeycode) == tasto.codice else { return .altro }
            let flag = evento.flags.rawValue
            guard flag & tasto.bit != 0 else { return .commandDestroSu }
            // Un altro modificatore gia' giu': e' una scorciatoia.
            let altri = flag & bitModificatori & ~tasto.bit
            // Solo Maiuscole (sinistro o destro): e' il gesto che rimette l'ultima dettatura.
            if altri != 0 { return altri & ~bitMaiuscole == 0 ? .commandDestroGiuConMaiuscole : .altro }
            return .commandDestroGiu
        case .keyDown:
            return evento.getIntegerValueField(.keyboardEventKeycode) == codiceEsc ? .esc : .altro
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            return .puntatore
        default:
            return nil
        }
    }
}

/// Possiede il canale corrente, lo controlla ogni 5 secondi e lo ricrea se serve.
private final class MotoreTasto: @unchecked Sendable {
    let condiviso = Condiviso()
    private let coda = DispatchQueue(label: "voce.tasto.supervisione", qos: .userInteractive)
    // Solo sulla coda.
    private var canale: CanaleTap?
    private var timer: DispatchSourceTimer?
    private var voluto = false

    func avvia() -> Bool {
        coda.sync {
            if voluto, canale != nil { return true }
            guard creaCanale() else { return false }
            voluto = true
            avviaTimer()
            return true
        }
    }

    func ferma() {
        coda.sync {
            voluto = false
            timer?.cancel()
            timer = nil
            canale?.ferma()
            canale = nil
        }
    }

    func ricrea() {
        coda.async { [self] in
            guard voluto else { return }
            canale?.ferma()
            canale = nil
            _ = creaCanale()
        }
    }

    func imposta(annullaAttivo: Bool) {
        condiviso.macchina.withLock { $0.annullaAttivo = annullaAttivo }
    }

    private func creaCanale() -> Bool {
        let nuovo = CanaleTap(condiviso: condiviso)
        guard nuovo.avvia() else { return false }
        // Un tasto rimasto "premuto" dal vecchio canale non deve contare.
        condiviso.macchina.withLock { stato in
            var pulita = MacchinaTasto()
            pulita.annullaAttivo = stato.annullaAttivo
            stato = pulita
        }
        canale = nuovo
        return true
    }

    private func avviaTimer() {
        let t = DispatchSource.makeTimerSource(queue: coda)
        t.schedule(deadline: .now() + 5, repeating: 5, leeway: .milliseconds(500))
        t.setEventHandler { [self] in controlla() }
        t.resume()
        timer = t
    }

    private func controlla() {
        guard voluto else { return }
        if let canale {
            if canale.sano() { return }
            canale.riattiva()
            if canale.sano() { return }
            canale.ferma()
            self.canale = nil
        }
        _ = creaCanale()
    }
}

@MainActor public final class AscoltoTasto {
    public var suAzione: ((AzioneTasto) -> Void)?
    /// Vero solo mentre si registra: Esc annulla e non arriva all'app sotto.
    public var annullaAttivo = false {
        didSet { motore.imposta(annullaAttivo: annullaAttivo) }
    }

    private let motore = MotoreTasto()
    private var osservatoreRisveglio: NSObjectProtocol?

    public init() {
        motore.condiviso.invia.withLock { invia in
            invia = { [weak self] azione in
                // Su main in ordine: il tap non aspetta mai il thread principale.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.suAzione?(azione) }
                }
            }
        }
    }

    /// Falso se manca il permesso Accessibilita'. Si puo' richiamare: non crea due tap.
    /// Il tasto che fa partire la dettatura. Si puo' cambiare mentre l'ascolto gira.
    public var tasto: TastoDettatura = .commandDestro {
        didSet {
            let nuovo = tasto
            motore.condiviso.tasto.withLock { $0 = nuovo }
        }
    }

    @discardableResult public func avvia() -> Bool {
        motore.imposta(annullaAttivo: annullaAttivo)
        guard motore.avvia() else { return false }
        if osservatoreRisveglio == nil {
            let motore = motore
            osservatoreRisveglio = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
            ) { _ in motore.ricrea() }
        }
        return true
    }

    public func ferma() {
        if let osservatoreRisveglio {
            NSWorkspace.shared.notificationCenter.removeObserver(osservatoreRisveglio)
            self.osservatoreRisveglio = nil
        }
        motore.ferma()
    }
}

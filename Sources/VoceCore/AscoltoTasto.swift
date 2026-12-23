import AppKit
import CoreGraphics
import Foundation
import os

/// `altro`: another keyboard key. `puntatore`: click or scroll wheel.
public enum EventoTasto: Equatable, Sendable { case commandDestroGiu, commandDestroGiuConMaiuscole, commandDestroSu, altro, puntatore, esc }
/// `premuto`: the key went down on its own. `tocco`: released right away. `tenuta`: released after being held.
/// `disturbo`: another key arrived while it was down, so it was a shortcut and not a dictation.
public enum AzioneTasto: Equatable, Sendable { case premuto, tocco, tenuta, disturbo, annulla, ripeti }

/// The dictation key: a modifier, recognized by its code and its bit in the event flags.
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

    /// Device bit in the flags; for Fn the flag is the public one.
    var bit: UInt64 {
        switch self {
        case .commandDestro: 0x10
        case .optionDestro: 0x40
        case .controlDestro: 0x2000
        case .fn: CGEventFlags.maskSecondaryFn.rawValue
        }
    }
}

/// Decides, without real events, when right Command was tapped on its own.
public struct MacchinaTasto: Sendable {
    public var annullaAttivo = false
    /// Beyond this duration the press is no longer a tap.
    static let durataMassima: TimeInterval = 0.4

    private var premuto = false
    private var inizio: TimeInterval = 0
    private var disturbato = false
    /// The key went down with Shift already held: a tap like this reinserts the last dictation, it doesn't start one.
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
            // Clicks and scroll count as a shortcut only at the start: someone holding the key to dictate may scroll.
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

// MARK: - System tap

private let codiceEsc: Int64 = 53
/// The device bits of the two Shift keys.
private let bitMaiuscole: UInt64 = 0x06
/// All the device bits of the modifiers (Control, Shift, Command, Option, right and left) plus Fn.
private let bitModificatori: UInt64 = 0x207F | CGEventFlags.maskSecondaryFn.rawValue

private func bit(_ tipo: CGEventType) -> CGEventMask { CGEventMask(1) << CGEventMask(tipo.rawValue) }

private let callbackTap: CGEventTapCallBack = { _, tipo, evento, info in
    guard let info else { return Unmanaged.passUnretained(evento) }
    let canale = Unmanaged<CanaleTap>.fromOpaque(info).takeUnretainedValue()
    return canale.gestisci(tipo, evento)
}

/// State shared between the tap thread, supervision and MainActor.
private final class Condiviso: @unchecked Sendable {
    let macchina = OSAllocatedUnfairLock(initialState: MacchinaTasto())
    let tasto = OSAllocatedUnfairLock(initialState: TastoDettatura.commandDestro)
    let invia = OSAllocatedUnfairLock<(@Sendable (AzioneTasto) -> Void)?>(initialState: nil)
}

/// A tap with its own thread and run loop. You create it, stop it, don't reuse it.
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

    /// False if the tap can't be created (Accessibility is missing).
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

        // In short turns: if ferma() arrives before the loop runs, the flag is still enough.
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

    /// True if the tap exists and is enabled.
    func sano() -> Bool {
        guard let porta = interno.withLockUnchecked({ $0.vivo ? $0.porta : nil }) else { return false }
        return CGEvent.tapIsEnabled(tap: porta)
    }

    func riattiva() {
        guard let porta = interno.withLockUnchecked({ $0.porta }) else { return }
        CGEvent.tapEnable(tap: porta, enable: true)
    }

    /// Runs on the tap thread: only the state machine and dispatch, nothing else.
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
            // The event names say «right Command», but they apply to the chosen key.
            let tasto = condiviso.tasto.withLock { $0 }
            guard evento.getIntegerValueField(.keyboardEventKeycode) == tasto.codice else { return .altro }
            let flag = evento.flags.rawValue
            guard flag & tasto.bit != 0 else { return .commandDestroSu }
            // Another modifier already down: it's a shortcut.
            let altri = flag & bitModificatori & ~tasto.bit
            // Only Shift (left or right): it's the gesture that reinserts the last dictation.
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

/// Owns the current channel, checks it every 5 seconds and recreates it if needed.
private final class MotoreTasto: @unchecked Sendable {
    let condiviso = Condiviso()
    private let coda = DispatchQueue(label: "voce.tasto.supervisione", qos: .userInteractive)
    // Only on the queue.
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
        // A key left "pressed" by the old channel must not count.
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
    /// True only while recording: Esc cancels and doesn't reach the app underneath.
    public var annullaAttivo = false {
        didSet { motore.imposta(annullaAttivo: annullaAttivo) }
    }

    private let motore = MotoreTasto()
    private var osservatoreRisveglio: NSObjectProtocol?

    public init() {
        motore.condiviso.invia.withLock { invia in
            invia = { [weak self] azione in
                // On main in order: the tap never waits for the main thread.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.suAzione?(azione) }
                }
            }
        }
    }

    /// False if the Accessibility permission is missing. Safe to call again: it doesn't create two taps.
    /// The key that starts dictation. Can be changed while listening is running.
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

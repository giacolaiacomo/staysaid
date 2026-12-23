import AppKit
import ApplicationServices
import Foundation

/// Where the cursor was: active app, window and field.
public struct PuntoInserimento: @unchecked Sendable {
    /// Identifier of the frontmost app.
    public let programma: String?
    let processo: pid_t
    let finestra: AXUIElement?
    let campo: AXUIElement?

    init(programma: String?, processo: pid_t, finestra: AXUIElement?, campo: AXUIElement?) {
        self.programma = programma
        self.processo = processo
        self.finestra = finestra
        self.campo = campo
    }

    @MainActor public static func leggi() -> PuntoInserimento? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let elemento = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(elemento, 0.3)
        return PuntoInserimento(programma: app.bundleIdentifier, processo: app.processIdentifier,
                                finestra: figlio(elemento, kAXFocusedWindowAttribute),
                                campo: figlio(elemento, kAXFocusedUIElementAttribute))
    }

    private static func figlio(_ elemento: AXUIElement, _ attributo: String) -> AXUIElement? {
        var valore: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elemento, attributo as CFString, &valore) == .success,
              let valore, CFGetTypeID(valore) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(valore, to: AXUIElement.self)
    }

    /// Same app, same window, same field. A window that cannot be read does not count as equal;
    /// the field is compared only if it can be read on both sides.
    public func stesso(di altro: PuntoInserimento) -> Bool {
        guard processo == altro.processo, programma == altro.programma,
              let finestra, let altra = altro.finestra, CFEqual(finestra, altra) else { return false }
        switch (campo, altro.campo) {
        case let (a?, b?): return CFEqual(a, b)
        case (nil, nil): return true
        default: return false
        }
    }
}

/// Return after paste, only in the chosen apps and only if the cursor has not moved.
public struct InvioDopoDettatura: Sendable {
    public var punto: @MainActor @Sendable () -> PuntoInserimento?
    /// Identifiers of the apps that get Return.
    public var programmi: @MainActor @Sendable () -> Set<String>
    public var premi: @MainActor @Sendable () -> Void

    public init(punto: @escaping @MainActor @Sendable () -> PuntoInserimento?,
                programmi: @escaping @MainActor @Sendable () -> Set<String>,
                premi: @escaping @MainActor @Sendable () -> Void) {
        self.punto = punto
        self.programmi = programmi
        self.premi = premi
    }

    /// The real one: accessibility and the system Return key.
    public static func diSistema(programmi: @escaping @MainActor @Sendable () -> Set<String>) -> InvioDopoDettatura {
        InvioDopoDettatura(
            punto: { PuntoInserimento.leggi() },
            programmi: programmi,
            premi: { premiInvio() }
        )
    }

    public static func daInviare(inizio: PuntoInserimento?, fine: PuntoInserimento?, programmi: Set<String>,
                                 saltato: Bool, esito: EsitoInserimento) -> Bool {
        guard !saltato, esito != .negliAppunti, let inizio, let fine,
              let programma = fine.programma, programmi.contains(programma) else { return false }
        return inizio.stesso(di: fine)
    }

    /// Return without modifiers: a Command still held down must not change its meaning.
    private static func premiInvio() {
        let sorgente = CGEventSource(stateID: .hidSystemState)
        for giu in [true, false] {
            guard let evento = CGEvent(keyboardEventSource: sorgente, virtualKey: 36, keyDown: giu) else { continue }
            evento.flags = []
            evento.post(tap: .cghidEventTap)
        }
    }
}

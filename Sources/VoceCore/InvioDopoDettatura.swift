import AppKit
import ApplicationServices
import Foundation

/// Dove stava il cursore: programma, finestra e campo attivi.
public struct PuntoInserimento: @unchecked Sendable {
    /// Identificativo del programma in primo piano.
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

    /// Stesso programma, stessa finestra, stesso campo. Una finestra che non si legge non vale come uguale;
    /// il campo si confronta solo se si legge da tutte e due le parti.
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

/// Invio dopo l'incolla, solo nei programmi scelti e solo se il cursore non si e' mosso.
public struct InvioDopoDettatura: Sendable {
    public var punto: @MainActor @Sendable () -> PuntoInserimento?
    /// Identificativi dei programmi dove si manda Invio.
    public var programmi: @MainActor @Sendable () -> Set<String>
    public var premi: @MainActor @Sendable () -> Void

    public init(punto: @escaping @MainActor @Sendable () -> PuntoInserimento?,
                programmi: @escaping @MainActor @Sendable () -> Set<String>,
                premi: @escaping @MainActor @Sendable () -> Void) {
        self.punto = punto
        self.programmi = programmi
        self.premi = premi
    }

    /// Quello vero: accessibilita' e tasto Invio di sistema.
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

    /// Invio senza modificatori: un Command ancora giu' non deve cambiarne il senso.
    private static func premiInvio() {
        let sorgente = CGEventSource(stateID: .hidSystemState)
        for giu in [true, false] {
            guard let evento = CGEvent(keyboardEventSource: sorgente, virtualKey: 36, keyDown: giu) else { continue }
            evento.flags = []
            evento.post(tap: .cghidEventTap)
        }
    }
}

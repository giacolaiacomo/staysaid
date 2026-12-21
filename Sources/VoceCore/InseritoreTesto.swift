import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Un elemento degli appunti: per ogni tipo, i suoi dati.
struct ElementoAppunti: Equatable, Sendable {
    var dati: [NSPasteboard.PasteboardType: Data]
}

/// Salvataggio, scrittura e ripristino degli appunti. Riceve il `NSPasteboard`, cosi' si prova con uno privato.
struct GestoreAppunti {
    let appunti: NSPasteboard

    static let tipoTransitorio = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    func salva() -> [ElementoAppunti] {
        (appunti.pasteboardItems ?? []).map { item in
            var dati: [NSPasteboard.PasteboardType: Data] = [:]
            for tipo in item.types {
                if let d = item.data(forType: tipo) { dati[tipo] = d }
            }
            return ElementoAppunti(dati: dati)
        }
    }

    /// Mette il testo negli appunti e torna il `changeCount` risultante.
    @discardableResult func scrivi(_ testo: String) -> Int {
        let item = NSPasteboardItem()
        item.setString(testo, forType: .string)
        item.setString("", forType: Self.tipoTransitorio) // i gestori di appunti lo ignorano
        appunti.clearContents()
        appunti.writeObjects([item])
        return appunti.changeCount
    }

    /// Rimette gli appunti di prima, ma solo se nessuno li ha toccati dopo di noi.
    @discardableResult func ripristina(_ salvati: [ElementoAppunti], seChangeCountE nostro: Int) -> Bool {
        guard appunti.changeCount == nostro else { return false }
        appunti.clearContents()
        let elementi: [NSPasteboardItem] = salvati.map { salvato in
            let item = NSPasteboardItem()
            for (tipo, dati) in salvato.dati { item.setData(dati, forType: tipo) }
            return item
        }
        if !elementi.isEmpty { appunti.writeObjects(elementi) }
        return true
    }
}

/// Fotografia del campo di testo attivo, per accorgersi che qualcosa e' stato incollato.
struct IstantaneaCampo: Equatable, Sendable {
    var valore: String?
    var inizio: Int?
    var lunghezza: Int?

    static func leggi() -> IstantaneaCampo? {
        let sistema = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sistema, 0.3)
        var attivo: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sistema, kAXFocusedUIElementAttribute as CFString, &attivo) == .success,
              let attivo, CFGetTypeID(attivo) == AXUIElementGetTypeID() else { return nil }
        let elemento = unsafeDowncast(attivo, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(elemento, 0.3)

        var foto = IstantaneaCampo()
        var valore: CFTypeRef?
        if AXUIElementCopyAttributeValue(elemento, kAXValueAttribute as CFString, &valore) == .success, let valore {
            foto.valore = (valore as? String) ?? String(describing: valore)
        }
        var selezione: CFTypeRef?
        if AXUIElementCopyAttributeValue(elemento, kAXSelectedTextRangeAttribute as CFString, &selezione) == .success,
           let selezione, CFGetTypeID(selezione) == AXValueGetTypeID() {
            var intervallo = CFRange()
            if AXValueGetValue(unsafeDowncast(selezione, to: AXValue.self), .cfRange, &intervallo) {
                foto.inizio = intervallo.location
                foto.lunghezza = intervallo.length
            }
        }
        if foto.valore == nil && foto.inizio == nil { return nil }
        return foto
    }
}

public final class InseritoreTesto: Inseritore {
    nonisolated(unsafe) let appunti: NSPasteboard

    public init() { self.appunti = .general }
    init(appunti: NSPasteboard) { self.appunti = appunti }

    public func inserisci(_ testo: String) async -> EsitoInserimento {
        guard !testo.isEmpty else { return .inserito }

        let gestore = GestoreAppunti(appunti: appunti)
        let salvati = gestore.salva()
        let nostro = gestore.scrivi(testo)

        // Senza permesso o con un campo password attivo si lascia solo il testo negli appunti.
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return .negliAppunti }

        let prima = IstantaneaCampo.leggi()
        Self.premiIncolla()
        guard let prima else { return .nonConfermato }

        var confermato = false
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { break }
            if let ora = IstantaneaCampo.leggi(), ora != prima { confermato = true; break }
        }
        guard confermato else { return .nonConfermato }

        try? await Task.sleep(for: .milliseconds(200))
        gestore.ripristina(salvati, seChangeCountE: nostro)
        return .inserito
    }

    /// Command+V, con i flag fissati a solo Command (il tasto della dettatura puo' essere ancora giu').
    private static func premiIncolla() {
        let sorgente = CGEventSource(stateID: .hidSystemState)
        for giu in [true, false] {
            guard let evento = CGEvent(keyboardEventSource: sorgente, virtualKey: 9, keyDown: giu) else { continue }
            evento.flags = .maskCommand
            evento.post(tap: .cghidEventTap)
        }
    }
}

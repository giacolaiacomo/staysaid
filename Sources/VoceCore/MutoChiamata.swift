import AppKit
import ApplicationServices
import Foundation
import Synchronization
import os

private let registroMuto = Logger(subsystem: "voce", category: "muto")

/// Condiviso tra coordinatore e registratore: chiuso, il microfono della riunione scrive solo silenzio.
public final class InterruttoreMuto: Sendable {
    private let chiuso = Atomic<Bool>(false)
    public init() {}
    public var inMuto: Bool { chiuso.load(ordering: .relaxed) }
    public func imposta(_ muto: Bool) { chiuso.store(muto, ordering: .relaxed) }
}

/// Si accorge di un muto letto male: la chiamata risulta in muto, ma il microfono sente una voce mentre gli altri tacciono.
/// Non registra niente da solo: dice solo quando avvisare, e chi registra decide.
struct SospettoMuto {
    /// Voce nel microfono: sopra circa -35 dBFS, nella scala 0...1 di `ControlloTracce`.
    static let voce: Float = 0.3
    /// Gli altri tacciono: sotto circa -42 dBFS. Con le casse la loro voce rientra nel microfono e non deve contare.
    static let quiete: Float = 0.15
    /// Quanta voce serve, sommata, prima di avvisare: una frase detta a qualcuno nella stanza non basta.
    static let quanta: TimeInterval = 8

    private var sentita: TimeInterval = 0

    /// Un giro di lettura in muto. Vero quando la voce sentita arriva a `quanta`.
    mutating func passo(microfono: Float, sistema: Float, durata: TimeInterval) -> Bool {
        if microfono >= Self.voce, sistema < Self.quiete { sentita += durata }
        return sentita >= Self.quanta
    }
}

/// Dice se chi registra e' in muto nella chiamata.
public protocol LettoreMuto: Sendable {
    /// `app`: radice del bundle, come `Chiamata.id`. Nil se adesso non si riesce a leggere.
    func inMuto(app: String) async -> Bool?
    /// La chiamata non interessa piu': si lascia l'app com'era.
    func finita() async
}

extension LettoreMuto {
    public func finita() async {}
}

/// Dal testo di un pulsante o di una voce di menu allo stato del microfono.
enum EtichettaMuto {
    private static let cosa = "(?:il |l'|l’)?(?:mio )?(?:microfono|audio)"
    private static let what = "(?:(?:my |your |the )?(?:microphone|mic|audio)|me|myself)"
    /// Il comando offerto e' il contrario dello stato: «Disattiva microfono» vuol dire che e' acceso.
    private static let acceso = "(?:disattiva|silenzia|spegni) \(cosa)|mute(?: \(what))?|turn off \(what)"
    private static let spento = "(?:attiva|riattiva|accendi) \(cosa)|unmute(?: \(what))?|turn on \(what)"

    /// Vero in muto, falso con il microfono acceso, nil se il testo non e' il comando del microfono.
    /// `generico`: accetta anche «audio» e «Mute», che altrove possono riguardare una chat, una scheda o un video.
    static func leggi(_ testo: String, generico: Bool) -> Bool? {
        var t = testo.lowercased().unicodeScalars.filter { $0.properties.generalCategory != .format }.reduce(into: "") { $0.unicodeScalars.append($1) }
        // «Disattiva audio, attualmente attivato», «Disattiva microfono (⌘ + D)».
        if let i = t.firstIndex(where: { $0 == "," || $0 == "(" || $0 == "⌘" }) { t = String(t[..<i]) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count < 60 else { return nil }
        if !generico, t.range(of: "microfono|microphone|\\bmic\\b", options: .regularExpression) == nil { return nil }
        if t.range(of: "^(?:\(acceso))$", options: .regularExpression) != nil { return false }
        if t.range(of: "^(?:\(spento))$", options: .regularExpression) != nil { return true }
        return nil
    }
}

/// Legge il comando del microfono nei menu e nelle finestre dell'app della chiamata, con il permesso Accessibilita'.
/// Trovato il pulsante lo tiene: rileggerlo costa pochissimo, cercarlo no.
public final class LettoreMutoAccessibilita: LettoreMuto, @unchecked Sendable {
    private let coda = DispatchQueue(label: "voce.muto", qos: .utility)

    // Solo su coda.
    private var app = ""
    private var trovato: AXUIElement?
    private var ultimo: Bool?
    /// App a cui si e' chiesto di mostrare il contenuto delle pagine.
    private var svegliate: [pid_t: AXUIElement] = [:]
    private var prossimaRicerca: ContinuousClock.Instant = .now

    private static let browser = ["com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.brave.Browser"]
    /// Qui il comando si chiama solo «audio» o «Mute». Altrove quelle parole silenziano chat, schede o video.
    private static let soloAudio = ["us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams"]
    private static let nodiMassimi = 6_000
    private static let durataMassima: Duration = .milliseconds(1_500)

    public init() {}

    public func inMuto(app: String) async -> Bool? {
        await withCheckedContinuation { c in coda.async { c.resume(returning: self.leggi(app)) } }
    }

    public func finita() async {
        await withCheckedContinuation { c in
            coda.async {
                for radice in self.svegliate.values { AXUIElementSetAttributeValue(radice, Self.mostraPagine as CFString, kCFBooleanFalse) }
                self.svegliate = [:]
                self.app = ""; self.trovato = nil; self.ultimo = nil
                c.resume()
            }
        }
    }

    /// Chrome e le app fatte di pagine web costruiscono i pulsanti per l'accessibilita' solo se qualcuno accende questo.
    private static let mostraPagine = "AXEnhancedUserInterface"

    private func leggi(_ id: String) -> Bool? {
        if id != app { app = id; trovato = nil; ultimo = nil; prossimaRicerca = .now }
        let generico = Self.soloAudio.contains(id)
        if let e = trovato {
            if let v = Self.stato(e, generico: generico) {
                if v != ultimo { registroMuto.notice("muto cambia in \(id, privacy: .public): \(v)") }
                ultimo = v
                return v
            }
            trovato = nil
        }
        guard ContinuousClock.now >= prossimaRicerca else { return nil }
        let inizio = ContinuousClock.now
        for processo in NSWorkspace.shared.runningApplications {
            guard let b = processo.bundleIdentifier, b == id || b.hasPrefix(id + ".") || id.hasPrefix(b + ".") else { continue }
            let radice = AXUIElementCreateApplication(processo.processIdentifier)
            AXUIElementSetMessagingTimeout(radice, 0.3)
            // Prima i menu: ci sono sempre, anche con la finestra nascosta. Quelli del browser non parlano della chiamata.
            var punti: [AXUIElement] = []
            if !Self.browser.contains(id), let menu = Self.attributo(radice, kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() {
                punti.append(unsafeDowncast(menu, to: AXUIElement.self))
            }
            punti += Self.attributo(radice, kAXWindowsAttribute) as? [AXUIElement] ?? []
            var pagine = false
            for punto in punti {
                if let (e, v) = Self.cerca(da: punto, generico: generico, entro: inizio + Self.durataMassima, pagine: &pagine) {
                    // Solo il nome del comando dell'app, mai contenuti: serve a capire una lettura sbagliata.
                    let ruolo = Self.attributo(e, kAXRoleAttribute) as? String ?? "", titolo = Self.attributo(e, kAXTitleAttribute) as? String ?? ""
                    let descrizione = Self.attributo(e, kAXDescriptionAttribute) as? String ?? "", segno = Self.attributo(e, kAXMenuItemMarkCharAttribute) as? String ?? ""
                    registroMuto.notice("comando del microfono in \(id, privacy: .public): \(ruolo, privacy: .public) «\(titolo, privacy: .public)» «\(descrizione, privacy: .public)» segno «\(segno, privacy: .public)» letto muto=\(v)")
                    trovato = e; ultimo = v
                    return v
                }
            }
            // Chrome risponde con un errore ma lo accende lo stesso, dopo un paio di secondi: l'esito non si guarda.
            let pid = processo.processIdentifier
            if !pagine, svegliate[pid] == nil, Self.browser.contains(id) || Self.soloAudio.contains(id),
               Self.attributo(radice, Self.mostraPagine) as? Bool != true {
                svegliate[pid] = radice
                AXUIElementSetAttributeValue(radice, Self.mostraPagine as CFString, kCFBooleanTrue)
            }
        }
        // In muto si cerca piu' spesso: quando riprende a parlare non deve perdere parole.
        let durata = ContinuousClock.now - inizio
        prossimaRicerca = .now + max(ultimo == true ? .seconds(1) : .seconds(3), durata * 5)
        return nil
    }

    /// In ampiezza: i comandi della chiamata stanno piu' in alto dei contenuti.
    private static func cerca(da radice: AXUIElement, generico: Bool, entro limite: ContinuousClock.Instant,
                              pagine: inout Bool) -> (AXUIElement, Bool)? {
        var fila = [radice], i = 0
        while i < fila.count, i < nodiMassimi, ContinuousClock.now < limite {
            let e = fila[i]
            i += 1
            let ruolo = attributo(e, kAXRoleAttribute) as? String ?? ""
            if ruolo == "AXWebArea" { pagine = true }
            if ruolo == kAXButtonRole || ruolo == kAXMenuItemRole || ruolo == kAXCheckBoxRole {
                if let v = stato(e, generico: generico) { return (e, v) }
            }
            if ruolo == kAXStaticTextRole || ruolo == kAXImageRole { continue }
            fila += attributo(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return nil
    }

    private static func stato(_ e: AXUIElement, generico: Bool) -> Bool? {
        // Fuori dalla chiamata la voce di menu c'e' ma e' spenta.
        if let attivo = attributo(e, kAXEnabledAttribute) as? Bool, !attivo { return nil }
        for chiave in [kAXTitleAttribute, kAXDescriptionAttribute] {
            guard let testo = attributo(e, chiave) as? String, let v = EtichettaMuto.leggi(testo, generico: generico) else { continue }
            // «Disattiva il microfono ✓»: il segno di spunta dice che e' gia' disattivato.
            if !v, let segno = attributo(e, kAXMenuItemMarkCharAttribute) as? String, !segno.isEmpty { return true }
            return v
        }
        return nil
    }

    private static func attributo(_ e: AXUIElement, _ chiave: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, chiave as CFString, &v) == .success ? v : nil
    }
}

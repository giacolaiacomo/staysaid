import AppKit
import ApplicationServices
import Foundation
import Synchronization
import os

private let registroMuto = Logger(subsystem: "voce", category: "muto")

/// Shared between coordinator and recorder: closed, the meeting mic writes only silence.
public final class InterruttoreMuto: Sendable {
    private let chiuso = Atomic<Bool>(false)
    public init() {}
    public var inMuto: Bool { chiuso.load(ordering: .relaxed) }
    public func imposta(_ muto: Bool) { chiuso.store(muto, ordering: .relaxed) }
}

/// Catches a misread mute: the call shows as muted, but the mic hears a voice while the others are silent.
/// It records nothing by itself: it only says when to warn, and whoever records decides.
struct SospettoMuto {
    /// Voice in the mic: above about -35 dBFS, on the 0...1 scale of `ControlloTracce`.
    static let voce: Float = 0.3
    /// The others are silent: below about -42 dBFS. With speakers their voice leaks back into the mic and must not count.
    static let quiete: Float = 0.15
    /// How much voice is needed, summed up, before warning: a sentence said to someone in the room isn't enough.
    static let quanta: TimeInterval = 8

    private var sentita: TimeInterval = 0

    /// One read cycle while muted. True when the heard voice reaches `quanta`.
    mutating func passo(microfono: Float, sistema: Float, durata: TimeInterval) -> Bool {
        if microfono >= Self.voce, sistema < Self.quiete { sentita += durata }
        return sentita >= Self.quanta
    }
}

/// Tells whether the person recording is muted in the call.
public protocol LettoreMuto: Sendable {
    /// `app`: bundle root, like `Chiamata.id`. Nil if it can't be read right now.
    func inMuto(app: String) async -> Bool?
    /// The call no longer matters: leave the app as it was.
    func finita() async
}

extension LettoreMuto {
    public func finita() async {}
}

/// From the text of a button or menu item to the mic state.
enum EtichettaMuto {
    private static let cosa = "(?:il |l'|l’)?(?:mio )?(?:microfono|audio)"
    private static let what = "(?:(?:my |your |the )?(?:microphone|mic|audio)|me|myself)"
    /// The offered command is the opposite of the state: «Disattiva microfono» means it's on.
    private static let acceso = "(?:disattiva|silenzia|spegni) \(cosa)|mute(?: \(what))?|turn off \(what)"
    private static let spento = "(?:attiva|riattiva|accendi) \(cosa)|unmute(?: \(what))?|turn on \(what)"

    /// True when muted, false with the mic on, nil if the text isn't the mic command.
    /// `generico`: also accept «audio» and «Mute», which elsewhere may refer to a chat, a tab or a video.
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

/// Reads the mic command in the call app's menus and windows, with the Accessibility permission.
/// Once it finds the button it keeps it: rereading it costs very little, searching for it doesn't.
public final class LettoreMutoAccessibilita: LettoreMuto, @unchecked Sendable {
    private let coda = DispatchQueue(label: "voce.muto", qos: .utility)

    // Only on coda.
    private var app = ""
    private var trovato: AXUIElement?
    private var ultimo: Bool?
    /// App already asked to expose the content of its pages.
    private var svegliate: [pid_t: AXUIElement] = [:]
    private var prossimaRicerca: ContinuousClock.Instant = .now

    private static let browser = ["com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.brave.Browser"]
    /// Here the command is just called «audio» or «Mute». Elsewhere those words mute chats, tabs or videos.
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

    /// Chrome and web-page-based apps build accessibility buttons only if someone turns this on.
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
            // Menus first: they're always there, even with the window hidden. The browser's menus aren't about the call.
            var punti: [AXUIElement] = []
            if !Self.browser.contains(id), let menu = Self.attributo(radice, kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() {
                punti.append(unsafeDowncast(menu, to: AXUIElement.self))
            }
            punti += Self.attributo(radice, kAXWindowsAttribute) as? [AXUIElement] ?? []
            var pagine = false
            for punto in punti {
                if let (e, v) = Self.cerca(da: punto, generico: generico, entro: inizio + Self.durataMassima, pagine: &pagine) {
                    // Only the name of the app's command, never content: it helps understand a wrong reading.
                    let ruolo = Self.attributo(e, kAXRoleAttribute) as? String ?? "", titolo = Self.attributo(e, kAXTitleAttribute) as? String ?? ""
                    let descrizione = Self.attributo(e, kAXDescriptionAttribute) as? String ?? "", segno = Self.attributo(e, kAXMenuItemMarkCharAttribute) as? String ?? ""
                    registroMuto.notice("comando del microfono in \(id, privacy: .public): \(ruolo, privacy: .public) «\(titolo, privacy: .public)» «\(descrizione, privacy: .public)» segno «\(segno, privacy: .public)» letto muto=\(v)")
                    trovato = e; ultimo = v
                    return v
                }
            }
            // Chrome answers with an error but turns it on anyway, after a couple of seconds: the outcome is ignored.
            let pid = processo.processIdentifier
            if !pagine, svegliate[pid] == nil, Self.browser.contains(id) || Self.soloAudio.contains(id),
               Self.attributo(radice, Self.mostraPagine) as? Bool != true {
                svegliate[pid] = radice
                AXUIElementSetAttributeValue(radice, Self.mostraPagine as CFString, kCFBooleanTrue)
            }
        }
        // While muted, look more often: when speaking resumes no words must be lost.
        let durata = ContinuousClock.now - inizio
        prossimaRicerca = .now + max(ultimo == true ? .seconds(1) : .seconds(3), durata * 5)
        return nil
    }

    /// Breadth-first: call controls sit higher up than content.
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
        // Outside the call the menu item exists but is disabled.
        if let attivo = attributo(e, kAXEnabledAttribute) as? Bool, !attivo { return nil }
        for chiave in [kAXTitleAttribute, kAXDescriptionAttribute] {
            guard let testo = attributo(e, chiave) as? String, let v = EtichettaMuto.leggi(testo, generico: generico) else { continue }
            // «Disattiva il microfono ✓»: the check mark says it's already muted.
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

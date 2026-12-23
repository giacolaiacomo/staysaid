import AppKit
import CoreAudio
import Foundation

/// A process with audio open, as Core Audio sees it.
public struct ProcessoAudio: Equatable, Sendable {
    public let bundle: String
    public let ingresso: Bool
    public let uscita: Bool
    public init(bundle: String, ingresso: Bool, uscita: Bool) {
        self.bundle = bundle; self.ingresso = ingresso; self.uscita = uscita
    }
}

/// What changed for a bundle root.
public enum PassoChiamata: Equatable, Sendable {
    case iniziata(String)
    case forseFinita(String)
    case finita(String)
}

/// Pure detection logic: gets the processes on every pass and says which calls start or end.
public struct MacchinaChiamate: Sendable {
    static let attesaInizio: TimeInterval = 4
    static let attesaForseFinita: TimeInterval = 120
    static let attesaFine: TimeInterval = 30

    private static let ignorati: Set<String> = [
        "it.gianlucola.staysaid", "it.gianlucola.vocely", "it.gianlucola.voce", "com.snaply.app", "com.apple.CoreSpeech", "com.apple.VoiceMemos",
        "com.apple.QuickTimePlayerX", "com.apple.Siri", "com.apple.assistantd",
    ]

    private struct Stato {
        /// Since when input and output have been active together, without interruption (before the call).
        var insiemeDa: TimeInterval?
        var inChiamata = false
        var ingressoSpentoDa: TimeInterval?
        var tuttoSpentoDa: TimeInterval?
        var forseInviata = false
    }

    private var radici: [String: Stato] = [:]

    public init() {}

    /// Bundle root, or nil if the process should be ignored.
    public static func radice(di bundle: String) -> String? {
        if bundle.isEmpty || ignorati.contains(bundle) { return nil }
        let radice: String
        if bundle.hasPrefix("com.apple.WebKit.") {
            radice = "com.apple.Safari"
        } else if bundle == "com.apple.avconferenced" {
            radice = "com.apple.FaceTime"
        } else {
            radice = bundle.split(separator: ".", omittingEmptySubsequences: false).prefix(3).joined(separator: ".")
        }
        return ignorati.contains(radice) ? nil : radice
    }

    public mutating func aggiorna(_ processi: [ProcessoAudio], adesso: TimeInterval) -> [PassoChiamata] {
        var ingresso = Set<String>(), uscita = Set<String>()
        for p in processi {
            guard let r = Self.radice(di: p.bundle) else { continue }
            if p.ingresso { ingresso.insert(r) }
            if p.uscita { uscita.insert(r) }
        }
        var passi: [PassoChiamata] = []
        // A root that dropped off the list counts as input and output off.
        for r in Set(radici.keys).union(ingresso).union(uscita).sorted() {
            let i = ingresso.contains(r), u = uscita.contains(r)
            var s = radici[r] ?? Stato()
            if !s.inChiamata {
                if i && u {
                    let da = s.insiemeDa ?? adesso
                    s.insiemeDa = da
                    if adesso - da >= Self.attesaInizio {
                        s = Stato(inChiamata: true)
                        passi.append(.iniziata(r))
                    }
                } else {
                    s.insiemeDa = nil
                }
            } else {
                if i {
                    s.ingressoSpentoDa = nil
                    s.forseInviata = false
                } else if s.ingressoSpentoDa == nil {
                    s.ingressoSpentoDa = adesso
                }
                if i || u {
                    s.tuttoSpentoDa = nil
                } else if s.tuttoSpentoDa == nil {
                    s.tuttoSpentoDa = adesso
                }
                if let t = s.tuttoSpentoDa, adesso - t >= Self.attesaFine {
                    passi.append(.finita(r))
                    radici[r] = nil
                    continue
                }
                if !i, u, !s.forseInviata, let t = s.ingressoSpentoDa, adesso - t >= Self.attesaForseFinita {
                    s.forseInviata = true
                    passi.append(.forseFinita(r))
                }
            }
            radici[r] = (s.inChiamata || s.insiemeDa != nil) ? s : nil
        }
        return passi
    }
}

/// Watches which apps use the microphone and audio output together.
@MainActor
public final class RilevatoreChiamate {
    private let suEvento: @MainActor (EventoChiamata) -> Void
    private var giro: Task<Void, Never>?
    private var attive: [String: Chiamata] = [:]

    public init(suEvento: @escaping @MainActor (EventoChiamata) -> Void) {
        self.suEvento = suEvento
    }

    /// A second call doesn't create a second loop.
    public func avvia() {
        guard giro == nil else { return }
        let consegna: @Sendable ([PassoChiamata]) async -> Bool = { [weak self] passi in
            await self?.consegna(passi) ?? false
        }
        giro = Task.detached(priority: .utility) {
            var macchina = MacchinaChiamate()
            while !Task.isCancelled {
                // If the read fails skip the pass: it doesn't count as silence.
                if let processi = LetturaAudio.processi() {
                    let passi = macchina.aggiorna(processi, adesso: ProcessInfo.processInfo.systemUptime)
                    if !passi.isEmpty {
                        let vivo = await consegna(passi)
                        if !vivo { return }
                    }
                }
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
            }
        }
    }

    public func ferma() {
        giro?.cancel()
        giro = nil
    }

    private func consegna(_ passi: [PassoChiamata]) -> Bool {
        for passo in passi {
            switch passo {
            case .iniziata(let r):
                let c = Chiamata(id: r, nome: Self.nome(perRadice: r))
                attive[r] = c
                suEvento(.iniziata(c))
            case .forseFinita(let r):
                suEvento(.forseFinita(attive[r] ?? Chiamata(id: r, nome: Self.nome(perRadice: r))))
            case .finita(let r):
                let c = attive.removeValue(forKey: r) ?? Chiamata(id: r, nome: Self.nome(perRadice: r))
                suEvento(.finita(c))
            }
        }
        return true
    }

    /// True if an app is using the microphone right now: the one with this root, or any app that can hold a call.
    /// One read of Core Audio; if it fails, false.
    public nonisolated static func usaIlMicrofono(_ radice: String? = nil) -> Bool {
        guard let processi = LetturaAudio.processi() else { return false }
        return processi.contains { p in
            guard p.ingresso, let sua = MacchinaChiamate.radice(di: p.bundle) else { return false }
            return radice == nil || radice == sua
        }
    }

    /// App name from its file, without `.app`; if not found, the last component of the root.
    nonisolated static func nome(perRadice radice: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: radice) {
            var nome = FileManager.default.displayName(atPath: url.path)
            if nome.hasSuffix(".app") { nome.removeLast(4) }
            if !nome.isEmpty { return nome }
        }
        return radice.split(separator: ".").last.map(String.init) ?? radice
    }
}

/// Reads the audio processes with Core Audio. Must be called off the main thread.
enum LetturaAudio {
    /// nil if the list can't be read: the caller skips the pass.
    static func processi() -> [ProcessoAudio]? {
        var indirizzo = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let sistema = AudioObjectID(kAudioObjectSystemObject)
        var byte: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sistema, &indirizzo, 0, nil, &byte) == noErr else { return nil }
        let dimensione = MemoryLayout<AudioObjectID>.size
        var lista = [AudioObjectID](repeating: 0, count: Int(byte) / dimensione)
        if lista.isEmpty { return [] }
        guard AudioObjectGetPropertyData(sistema, &indirizzo, 0, nil, &byte, &lista) == noErr else { return nil }
        lista = Array(lista.prefix(Int(byte) / dimensione))

        var risultato: [ProcessoAudio] = []
        for oggetto in lista {
            // A process that vanishes between the list and the read is simply gone.
            guard let bundle = testo(oggetto, kAudioProcessPropertyBundleID),
                  let ingresso = intero(oggetto, kAudioProcessPropertyIsRunningInput),
                  let uscita = intero(oggetto, kAudioProcessPropertyIsRunningOutput) else { continue }
            if ingresso == 0 && uscita == 0 { continue }
            risultato.append(ProcessoAudio(bundle: bundle, ingresso: ingresso != 0, uscita: uscita != 0))
        }
        return risultato
    }

    private static func intero(_ oggetto: AudioObjectID, _ selettore: AudioObjectPropertySelector) -> UInt32? {
        var indirizzo = AudioObjectPropertyAddress(mSelector: selettore, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var valore: UInt32 = 0
        var byte = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(oggetto, &indirizzo, 0, nil, &byte, &valore) == noErr ? valore : nil
    }

    private static func testo(_ oggetto: AudioObjectID, _ selettore: AudioObjectPropertySelector) -> String? {
        var indirizzo = AudioObjectPropertyAddress(mSelector: selettore, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var valore: Unmanaged<CFString>?
        var byte = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(oggetto, &indirizzo, 0, nil, &byte, &valore) == noErr else { return nil }
        return valore?.takeRetainedValue() as String?
    }
}

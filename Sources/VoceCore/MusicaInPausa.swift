import AppKit
import CoreAudio
import Foundation

/// Pauses what is playing on the Mac while a dictation is recorded, and starts it again afterwards.
/// It presses play/pause only when something is playing, and presses it again only if it was the one to pause.
@MainActor
public final class MusicaInPausa {
    private let suona: @MainActor () -> Bool
    private let tasto: @MainActor () -> Void
    private let attesa: Duration

    private var registrando = false
    private var messaInPausa = false
    /// The pause not yet decided. The tests await it instead of guessing how long it takes.
    private(set) var inAttesa: Task<Void, Never>?

    /// `suona`: is another program playing audio right now. `tasto`: presses the play/pause media key.
    /// `attesa`: how long a dictation must last before the music is paused (a key held by mistake is discarded sooner).
    public init(suona: @escaping @MainActor () -> Bool = MusicaInPausa.qualcosaSuona,
                tasto: @escaping @MainActor () -> Void = MusicaInPausa.premiPlayPausa,
                attesa: Duration = .milliseconds(600)) {
        self.suona = suona
        self.tasto = tasto
        self.attesa = attesa
    }

    /// Called at every change of the dictation state. `permesso` is false when the switch is off
    /// or a call or a recording is in progress: then nothing is paused (what was paused is still resumed).
    public func dettatura(registra: Bool, permesso: Bool) {
        // Repeated calls with the same value change nothing.
        guard registra != registrando else { return }
        registrando = registra

        if registra {
            // Playing both now and after the wait: a sound that only starts meanwhile (a notification) is not music,
            // and the key would start the last player instead of pausing it.
            guard permesso, suona() else { return }
            inAttesa = Task { [weak self, attesa] in
                try? await Task.sleep(for: attesa)
                // Cancelled means this dictation is over, even if another one has started since.
                guard !Task.isCancelled else { return }
                self?.pausa()
            }
        } else {
            inAttesa?.cancel()
            inAttesa = nil
            guard messaInPausa else { return }
            messaInPausa = false
            tasto()
        }
    }

    private func pausa() {
        guard registrando, suona() else { return }
        messaInPausa = true
        tasto()
    }

    /// True when a program other than Staysaid is sending audio to the output.
    public static func qualcosaSuona() -> Bool {
        let sistema = AudioObjectID(kAudioObjectSystemObject)
        var indirizzo = indirizzoGlobale(kAudioHardwarePropertyProcessObjectList)
        var dimensione: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sistema, &indirizzo, 0, nil, &dimensione) == noErr, dimensione > 0 else { return false }
        var lista = [AudioObjectID](repeating: 0, count: Int(dimensione) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sistema, &indirizzo, 0, nil, &dimensione, &lista) == noErr else { return false }
        let mio = getpid()
        // The list may have shrunk between the two reads.
        return lista.prefix(Int(dimensione) / MemoryLayout<AudioObjectID>.size).contains { processo in
            leggi(processo, kAudioProcessPropertyPID, pid_t(0)) != mio
                && (leggi(processo, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0
        }
    }

    /// The play/pause media key, as from the keyboard.
    public static func premiPlayPausa() {
        for giu in [true, false] {
            // Subtype 8 is a media key; 16 is NX_KEYTYPE_PLAY.
            let evento = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                            modifierFlags: NSEvent.ModifierFlags(rawValue: giu ? 0xA00 : 0xB00),
                                            timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                            data1: (16 << 16) | ((giu ? 0xA : 0xB) << 8), data2: -1)
            evento?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    private static func indirizzoGlobale(_ selettore: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selettore, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func leggi<T: BitwiseCopyable>(_ oggetto: AudioObjectID, _ selettore: AudioObjectPropertySelector, _ iniziale: T) -> T? {
        var indirizzo = indirizzoGlobale(selettore)
        var valore = iniziale
        var dimensione = UInt32(MemoryLayout<T>.size)
        let stato = withUnsafeMutableBytes(of: &valore) { byte in
            AudioObjectGetPropertyData(oggetto, &indirizzo, 0, nil, &dimensione, byte.baseAddress!)
        }
        return stato == noErr ? valore : nil
    }
}

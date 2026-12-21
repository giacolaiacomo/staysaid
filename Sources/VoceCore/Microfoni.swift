import AVFoundation
import CoreAudio
import Foundation
import os

/// Un ingresso audio del Mac.
public struct Microfono: Sendable, Identifiable, Equatable {
    /// Identificativo stabile del dispositivo: resta uguale tra un avvio e l'altro.
    public let id: String
    public let nome: String
}

/// I microfoni collegati e quello scelto dall'utente. Nil: quello di sistema.
public enum Microfoni {
    private static let scelta = OSAllocatedUnfairLock<String?>(initialState: nil)

    public static var scelto: String? {
        get { scelta.withLock { $0 } }
        set { scelta.withLock { $0 = newValue } }
    }

    public static func elenco() -> [Microfono] {
        dispositivi().compactMap { id in
            guard canaliIngresso(id) > 0, let uid = stringa(id, kAudioDevicePropertyDeviceUID),
                  let nome = stringa(id, kAudioObjectPropertyName) else { return nil }
            return Microfono(id: uid, nome: nome)
        }
    }

    /// Mette sul motore il microfono scelto. Se non c'e' piu' (scollegato) resta quello di sistema.
    static func applica(a motore: AVAudioEngine) {
        guard let uid = scelto,
              var id = dispositivi().first(where: { canaliIngresso($0) > 0 && stringa($0, kAudioDevicePropertyDeviceUID) == uid }),
              let unita = motore.inputNode.audioUnit else { return }
        AudioUnitSetProperty(unita, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id,
                             UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    private static func dispositivi() -> [AudioDeviceID] {
        var indirizzo = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var byte: UInt32 = 0
        let sistema = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sistema, &indirizzo, 0, nil, &byte) == noErr else { return [] }
        var lista = [AudioDeviceID](repeating: 0, count: Int(byte) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sistema, &indirizzo, 0, nil, &byte, &lista) == noErr else { return [] }
        return lista
    }

    private static func canaliIngresso(_ id: AudioDeviceID) -> Int {
        var indirizzo = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                   mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var byte: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &indirizzo, 0, nil, &byte) == noErr, byte > 0 else { return 0 }
        let memoria = UnsafeMutableRawPointer.allocate(byteCount: Int(byte), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memoria.deallocate() }
        guard AudioObjectGetPropertyData(id, &indirizzo, 0, nil, &byte, memoria) == noErr else { return 0 }
        let lista = UnsafeMutableAudioBufferListPointer(memoria.assumingMemoryBound(to: AudioBufferList.self))
        return lista.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringa(_ id: AudioDeviceID, _ selettore: AudioObjectPropertySelector) -> String? {
        var indirizzo = AudioObjectPropertyAddress(mSelector: selettore, mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
        var valore: Unmanaged<CFString>?
        var byte = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &indirizzo, 0, nil, &byte, &valore) == noErr, let valore else { return nil }
        return valore.takeRetainedValue() as String
    }
}

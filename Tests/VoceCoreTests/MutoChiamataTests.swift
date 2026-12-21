import Testing
@testable import VoceCore

@Suite struct EtichettaMutoTests {
    @Test(arguments: ["Disattiva microfono", "\u{200E}Disattiva il microfono", "Disattiva microfono (⌘ + d)", "Turn off microphone", "Mute microphone", "Mute mic"])
    func microfonoAcceso(testo: String) { #expect(EtichettaMuto.leggi(testo, generico: false) == false) }

    @Test(arguments: ["Attiva microfono", "Attiva il microfono", "Riattiva microfono", "Turn on microphone (⌘ + d)", "Unmute mic"])
    func inMuto(testo: String) { #expect(EtichettaMuto.leggi(testo, generico: false) == true) }

    @Test func parolePiuGenericheSoloDoveServono() {
        #expect(EtichettaMuto.leggi("Attiva il mio audio", generico: true) == true)
        #expect(EtichettaMuto.leggi("Disattiva audio, attualmente attivato", generico: true) == false)
        #expect(EtichettaMuto.leggi("Unmute my audio, currently muted", generico: true) == true)
        #expect(EtichettaMuto.leggi("Mute", generico: true) == false)
        #expect(EtichettaMuto.leggi("Attiva audio", generico: false) == nil)
        #expect(EtichettaMuto.leggi("Unmute", generico: false) == nil)
    }

    @Test(arguments: ["Disattiva l'audio del sito", "Disattiva il microfono di Anna", "Microfono", "Attiva microfono accessorio", "Impostazioni microfono", "Mute all", ""])
    func altriComandiNonContano(testo: String) { #expect(EtichettaMuto.leggi(testo, generico: true) == nil) }
}

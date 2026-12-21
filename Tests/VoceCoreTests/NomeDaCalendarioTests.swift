import Foundation
import Testing
@testable import VoceCore

private let base = Date(timeIntervalSince1970: 1_800_000_000)
private func minuti(_ m: Double) -> Date { base.addingTimeInterval(m * 60) }
private func evento(_ titolo: String, _ da: Double, _ a: Double, giorno: Bool = false, rifiutato: Bool = false) -> EventoCalendario {
    EventoCalendario(titolo: titolo, inizio: minuti(da), fine: minuti(a), tuttoIlGiorno: giorno, rifiutato: rifiutato)
}

@Suite struct NomeDaCalendarioTests {
    @Test func eventoInCorso() {
        #expect(NomeDaCalendario.scegli([evento("Acme settimanale", 0, 30)], adesso: minuti(2)) == "Acme settimanale")
    }

    @Test func entratoInAnticipo() {
        #expect(NomeDaCalendario.scegli([evento("Allineamento", 10, 40)], adesso: minuti(0)) == "Allineamento")
    }

    @Test func troppoPrestoOGiaFinito() {
        #expect(NomeDaCalendario.scegli([evento("Dopo", 30, 60)], adesso: minuti(0)) == nil)
        #expect(NomeDaCalendario.scegli([evento("Prima", -60, -5)], adesso: minuti(0)) == nil)
    }

    @Test func nienteEventi() {
        #expect(NomeDaCalendario.scegli([], adesso: minuti(0)) == nil)
    }

    @Test func saltaGiornateInterERifiutatiESenzaTitolo() {
        let eventi = [evento("Ferie", -600, 600, giorno: true), evento("Rifiutata", 0, 30, rifiutato: true), evento("  ", 0, 30)]
        #expect(NomeDaCalendario.scegli(eventi, adesso: minuti(1)) == nil)
    }

    @Test func traDueVinceQuelloCheCominciaAdesso() {
        // Un blocco lungo e una riunione che comincia ora.
        let eventi = [evento("Lavoro concentrato", -90, 60), evento("Cliente", 0, 30)]
        #expect(NomeDaCalendario.scegli(eventi, adesso: minuti(1)) == "Cliente")
        // La riunione di prima sfora, si entra in quella dopo due minuti prima.
        let diFila = [evento("Prima", -30, 0.5), evento("Seconda", 2, 30)]
        #expect(NomeDaCalendario.scegli(diFila, adesso: minuti(0)) == "Seconda")
    }

    @Test func dueCheCominicianoInsiemeNonSiSceglie() {
        let eventi = [evento("Una", 0, 30), evento("Altra", 0, 60)]
        #expect(NomeDaCalendario.scegli(eventi, adesso: minuti(1)) == nil)
    }

    @Test func ilTitoloSiPulisce() {
        #expect(NomeDaCalendario.scegli([evento("  Budget\n2027  ", 0, 30)], adesso: minuti(1)) == "Budget 2027")
    }
}

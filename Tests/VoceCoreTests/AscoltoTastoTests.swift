import Foundation
import Testing
@testable import VoceCore

@Suite struct MacchinaTastoTests {
    @Test func toccoBreveDaTocco() {
        var m = MacchinaTasto()
        #expect(m.ricevi(.commandDestroGiu, al: 10) == .premuto)
        #expect(m.ricevi(.commandDestroSu, al: 10.2) == .tocco)
    }

    @Test func maiuscoleEUnToccoRimettonoLUltimaDettatura() {
        var m = MacchinaTasto()
        // Nessun «premuto»: tenendolo giu' non parte una registrazione.
        #expect(m.ricevi(.commandDestroGiuConMaiuscole, al: 10) == nil)
        #expect(m.ricevi(.commandDestroSu, al: 10.2) == .ripeti)
        // Con un altro tasto in mezzo e' una scorciatoia; tenuto a lungo non fa niente.
        _ = m.ricevi(.commandDestroGiuConMaiuscole, al: 20)
        _ = m.ricevi(.altro, al: 20.1)
        #expect(m.ricevi(.commandDestroSu, al: 20.2) == nil)
        _ = m.ricevi(.commandDestroGiuConMaiuscole, al: 30)
        #expect(m.ricevi(.commandDestroSu, al: 31) == nil)
        // Il tocco dopo torna normale.
        #expect(m.ricevi(.commandDestroGiu, al: 40) == .premuto)
        #expect(m.ricevi(.commandDestroSu, al: 40.2) == .tocco)
    }

    @Test func pressioneOltreQuattroDecimiNonETocco() {
        var m = MacchinaTasto()
        _ = m.ricevi(.commandDestroGiu, al: 10)
        #expect(m.ricevi(.commandDestroSu, al: 10.5) == .tenuta)
    }

    @Test func commandDestroPiuCAnnullaIlTocco() {
        var m = MacchinaTasto()
        _ = m.ricevi(.commandDestroGiu, al: 10)
        #expect(m.ricevi(.altro, al: 10.1) == .disturbo)
        #expect(m.ricevi(.altro, al: 10.15) == nil)
        #expect(m.ricevi(.commandDestroSu, al: 10.2) == nil)
    }

    @Test func clicERotellaDisturbanoSoloAllInizio() {
        var m = MacchinaTasto()
        _ = m.ricevi(.commandDestroGiu, al: 10)
        #expect(m.ricevi(.puntatore, al: 10.1) == .disturbo)
        #expect(m.ricevi(.commandDestroSu, al: 11) == nil)
        _ = m.ricevi(.commandDestroGiu, al: 20)
        #expect(m.ricevi(.puntatore, al: 21) == nil)
        #expect(m.ricevi(.commandDestroSu, al: 22) == .tenuta)
    }

    @Test func rilascioSenzaPressioneNonFaNulla() {
        var m = MacchinaTasto()
        #expect(m.ricevi(.commandDestroSu, al: 10) == nil)
    }

    @Test func dueToccoDiFilaDannoDueAzioni() {
        var m = MacchinaTasto()
        var azioni: [AzioneTasto] = []
        for inizio in [10.0, 11.0] {
            _ = m.ricevi(.commandDestroGiu, al: inizio)
            if let a = m.ricevi(.commandDestroSu, al: inizio + 0.1) { azioni.append(a) }
        }
        #expect(azioni == [.tocco, .tocco])
    }

    @Test func dopoUnTocco_annullatoIlSuccessivoTornaAToccare() {
        var m = MacchinaTasto()
        _ = m.ricevi(.commandDestroGiu, al: 10)
        _ = m.ricevi(.altro, al: 10.1)
        _ = m.ricevi(.commandDestroSu, al: 10.2)
        _ = m.ricevi(.commandDestroGiu, al: 11)
        #expect(m.ricevi(.commandDestroSu, al: 11.1) == .tocco)
    }

    @Test func escConAnnullaAttivoAnnulla() {
        var m = MacchinaTasto()
        m.annullaAttivo = true
        #expect(m.ricevi(.esc, al: 10) == .annulla)
    }

    @Test func escConAnnullaNonAttivoNonFaNulla() {
        var m = MacchinaTasto()
        #expect(m.ricevi(.esc, al: 10) == nil)
    }
}

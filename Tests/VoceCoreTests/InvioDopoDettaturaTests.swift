import ApplicationServices
import Foundation
import Testing
@testable import VoceCore

@Suite struct InvioDopoDettaturaTests {
    private let finestra = AXUIElementCreateApplication(101)
    private let altraFinestra = AXUIElementCreateApplication(102)
    private let campo = AXUIElementCreateApplication(201)
    private let altroCampo = AXUIElementCreateApplication(202)
    private let terminale = "com.apple.Terminal"

    private func punto(_ programma: String? = "com.apple.Terminal", processo: pid_t = 7,
                       finestra: AXUIElement?, campo: AXUIElement?) -> PuntoInserimento {
        PuntoInserimento(programma: programma, processo: processo, finestra: finestra, campo: campo)
    }

    private func invia(_ inizio: PuntoInserimento?, _ fine: PuntoInserimento?, programmi: Set<String>? = nil,
                       saltato: Bool = false, esito: EsitoInserimento = .inserito) -> Bool {
        InvioDopoDettatura.daInviare(inizio: inizio, fine: fine, programmi: programmi ?? [terminale],
                                     saltato: saltato, esito: esito)
    }

    @Test func stessoPuntoInUnProgrammoScelto() {
        let p = punto(finestra: finestra, campo: campo)
        #expect(invia(p, punto(finestra: finestra, campo: campo)))
        #expect(invia(p, p, esito: .nonConfermato))
    }

    @Test func programmaNonScelto() {
        let p = punto("com.apple.mail", finestra: finestra, campo: campo)
        #expect(!invia(p, p))
        #expect(!invia(p, p, programmi: []))
    }

    @Test func cambiatoQualcosa() {
        let p = punto(finestra: finestra, campo: campo)
        #expect(!invia(p, punto(finestra: altraFinestra, campo: campo)))
        #expect(!invia(p, punto(finestra: finestra, campo: altroCampo)))
        #expect(!invia(p, punto(processo: 8, finestra: finestra, campo: campo)))
        #expect(!invia(punto("com.apple.mail", finestra: finestra, campo: campo), p))
    }

    @Test func quelloCheNonSiLegge() {
        let p = punto(finestra: finestra, campo: campo)
        #expect(!invia(nil, p))
        #expect(!invia(p, nil))
        #expect(!invia(punto(finestra: nil, campo: campo), punto(finestra: nil, campo: campo)))
        #expect(!invia(p, punto(finestra: finestra, campo: nil)))
        // Il campo che non si legge da nessuna delle due parti: basta la finestra.
        #expect(invia(punto(finestra: finestra, campo: nil), punto(finestra: finestra, campo: nil)))
    }

    @Test func doppioToccoOSoloAppunti() {
        let p = punto(finestra: finestra, campo: campo)
        #expect(!invia(p, p, saltato: true))
        #expect(!invia(p, p, esito: .negliAppunti))
    }
}

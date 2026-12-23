import AppKit
import Observation
import SwiftUI
import VoceCore

@MainActor @Observable
final class ModelloDomanda {
    enum Domanda: Equatable { case inizio(String), fine }
    var domanda: Domanda?
}

/// Prompt at the top right of the screen with the pointer: you click it without taking focus from the call app.
@MainActor
final class DomandaRiunione {
    private let modello = ModelloDomanda()
    private let riunioni: CoordinatoreRiunioni
    private let pannello: PannelloDomanda
    private static let dimensione = NSSize(width: 360, height: 104)
    private static let margine: CGFloat = 16

    init(riunioni: CoordinatoreRiunioni) {
        self.riunioni = riunioni
        pannello = PannelloDomanda(contentRect: NSRect(origin: .zero, size: Self.dimensione),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        pannello.isFloatingPanel = true
        pannello.level = .statusBar
        pannello.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        pannello.isOpaque = false
        pannello.backgroundColor = .clear
        pannello.hasShadow = true
        pannello.hidesOnDeactivate = false
        pannello.isReleasedWhenClosed = false
        pannello.animationBehavior = .none
        pannello.isMovableByWindowBackground = false

        let fondo = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.dimensione))
        fondo.material = .popover
        fondo.blendingMode = .behindWindow
        fondo.state = .active
        fondo.wantsLayer = true
        fondo.layer?.cornerRadius = 14
        fondo.layer?.masksToBounds = true

        let vista = VistaCliccabile(rootView: VistaDomanda(modello: modello) { [weak self] si in self?.risposta(si) })
        vista.sizingOptions = []
        vista.frame = fondo.bounds
        vista.autoresizingMask = [.width, .height]
        fondo.addSubview(vista)
        pannello.contentView = fondo
    }

    /// Visible only while the coordinator is waiting for an answer.
    func segui(_ stato: StatoRiunioni) {
        switch stato {
        case .chiede(let chiamata): mostra(.inizio(chiamata.nome))
        case .chiedeFine: mostra(.fine)
        case .nessuna, .avvio, .registra, .chiude: nascondi()
        }
    }

    private func risposta(_ si: Bool) {
        guard let domanda = modello.domanda else { return }
        // Dismiss right away: a double click must not answer twice.
        nascondi()
        switch domanda {
        case .inizio: riunioni.rispondi(registra: si)
        case .fine: riunioni.rispondiFine(ferma: si)
        }
    }

    private func mostra(_ domanda: ModelloDomanda.Domanda) {
        let nuova = modello.domanda != domanda
        modello.domanda = domanda
        if !pannello.isVisible { posiziona() }
        pannello.orderFrontRegardless()
        pannello.invalidateShadow()
        if nuova {
            NSAccessibility.post(element: pannello, notification: .announcementRequested, userInfo: [
                .announcement: VistaDomanda.titolo(domanda),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    private func nascondi() {
        modello.domanda = nil
        pannello.orderOut(nil)
    }

    private func posiziona() {
        let puntatore = NSEvent.mouseLocation
        guard let schermo = NSScreen.screens.first(where: { NSMouseInRect(puntatore, $0.frame, false) }) ?? NSScreen.main else { return }
        let area = schermo.visibleFrame
        pannello.setFrameOrigin(NSPoint(x: area.maxX - Self.dimensione.width - Self.margine,
                                        y: area.maxY - Self.dimensione.height - Self.margine))
    }
}

/// Never becomes the key window: focus stays with the call app.
private final class PannelloDomanda: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The first click reaches the buttons even if the window isn't active.
private final class VistaCliccabile<Contenuto: View>: NSHostingView<Contenuto> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct VistaDomanda: View {
    let modello: ModelloDomanda
    let rispondi: (Bool) -> Void

    static func titolo(_ domanda: ModelloDomanda.Domanda) -> String {
        switch domanda {
        case .inizio(let nome): "Chiamata in corso su %@".loc(nome)
        case .fine: "La chiamata sembra finita".loc
        }
    }

    var body: some View {
        if let domanda = modello.domanda {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: domanda == .fine ? "phone.down.fill" : "person.2.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.titolo(domanda))
                            .font(.headline)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                        Text("Staysaid")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button((domanda == .fine ? "Continua" : "Non ora").loc) { rispondi(false) }
                        .buttonStyle(.bordered)
                    Button((domanda == .fine ? "Ferma e salva" : "Registra").loc) { rispondi(true) }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
            // The panel is never active: without this the buttons would look disabled.
            .environment(\.appearsActive, true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Self.titolo(domanda))
        }
    }
}

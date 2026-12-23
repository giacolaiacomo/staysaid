import AppKit
import Observation
import SwiftUI
import VoceCore

@MainActor @Observable
final class ModelloIndicatore {
    enum Modo: Equatable { case nascosto, registra(Date), trascrive, avviso(String, errore: Bool) }
    var modo: Modo = .nascosto
    /// 0...1, from the recorder.
    var livello: Float = 0
}

/// Panel at the bottom center of the screen with the pointer: takes neither focus nor clicks.
@MainActor
final class Indicatore {
    let modello = ModelloIndicatore()
    private let pannello: PannelloIndicatore
    private var base: StatoDettatura = .ferma
    private var gettoneAvviso: Int?
    private var contatore = 0
    private static let dimensione = NSSize(width: 420, height: 64)

    init() {
        pannello = PannelloIndicatore(contentRect: NSRect(origin: .zero, size: Self.dimensione),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        pannello.isFloatingPanel = true
        pannello.level = .statusBar
        pannello.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        pannello.ignoresMouseEvents = true
        pannello.isOpaque = false
        pannello.backgroundColor = .clear
        pannello.hasShadow = false
        pannello.hidesOnDeactivate = false
        pannello.isReleasedWhenClosed = false
        pannello.animationBehavior = .none
        let vista = NSHostingView(rootView: VistaIndicatore(modello: modello))
        vista.sizingOptions = []
        vista.frame = NSRect(origin: .zero, size: Self.dimensione)
        pannello.contentView = vista
    }

    /// Follows the coordinator's state; a notice on screen stays until it expires, unless a new recording starts.
    func segui(_ stato: StatoDettatura) {
        base = stato
        if case .registra = stato { gettoneAvviso = nil; modello.livello = 0 }
        if gettoneAvviso == nil { applicaBase() }
    }

    func avviso(_ testo: String, errore: Bool, per durata: Duration) {
        contatore += 1
        let gettone = contatore
        gettoneAvviso = gettone
        mostra(.avviso(testo, errore: errore))
        Task {
            try? await Task.sleep(for: durata)
            guard self.gettoneAvviso == gettone else { return }
            self.gettoneAvviso = nil
            self.applicaBase()
        }
    }

    private func applicaBase() {
        switch base {
        case .registra(let inizio): mostra(.registra(inizio))
        case .trascrive: mostra(.trascrive)
        case .ferma, .errore: mostra(.nascosto)
        }
    }

    private func mostra(_ modo: ModelloIndicatore.Modo) {
        modello.modo = modo
        if modo == .nascosto {
            pannello.orderOut(nil)
            return
        }
        if !pannello.isVisible { posiziona() }
        pannello.orderFrontRegardless()
    }

    private func posiziona() {
        let puntatore = NSEvent.mouseLocation
        guard let schermo = NSScreen.screens.first(where: { NSMouseInRect(puntatore, $0.frame, false) }) ?? NSScreen.main else { return }
        let area = schermo.visibleFrame
        pannello.setFrameOrigin(NSPoint(x: area.midX - Self.dimensione.width / 2, y: area.minY + 24))
    }
}

private final class PannelloIndicatore: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct VistaIndicatore: View {
    let modello: ModelloIndicatore

    var body: some View {
        ZStack {
            if modello.modo != .nascosto {
                contenuto
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(.black.opacity(0.8)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var contenuto: some View {
        switch modello.modo {
        case .registra(let inizio):
            HStack(spacing: 10) {
                LogoVoce().fill(Color.vermiglio).frame(width: 11, height: 15)
                BarreLivello(livello: modello.livello)
                Text(inizio, style: .timer).monospacedDigit()
            }
        case .trascrive:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(.white)
                Text("Trascrivo…")
            }
        case .avviso(let testo, let errore):
            HStack(spacing: 8) {
                Image(systemName: errore ? "exclamationmark.triangle.fill" : "doc.on.clipboard")
                    .foregroundStyle(errore ? .yellow : .white)
                Text(testo.loc)
            }
        case .nascosto:
            EmptyView()
        }
    }
}

struct BarreLivello: View {
    let livello: Float
    private static let pesi: [CGFloat] = [0.45, 0.75, 1, 0.75, 0.45]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.pesi.indices, id: \.self) { i in
                Capsule().fill(.white).frame(width: 3, height: 4 + 14 * CGFloat(min(max(livello, 0), 1)) * Self.pesi[i])
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.08), value: livello)
    }
}

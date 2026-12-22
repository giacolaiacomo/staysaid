import AppKit
import Observation
import SwiftUI
import VoceCore

@MainActor @Observable
final class ModelloPillola {
    /// La riunione che si sta registrando; nil se la pillola e' nascosta.
    var riunione: Riunione?
    /// Il puntatore e' sopra: si vedono i pulsanti.
    var aperta = false
    /// Primo clic su Elimina: si chiede conferma.
    var confermaElimina = false
    /// Un segno appena messo: lo si dice per un attimo al posto del tempo.
    var segnato = false
    /// Registrazione finita o testo pronto: si chiede il nome. Nil se non si sta chiedendo.
    var domanda: DomandaNome?
    var testoNome = ""
    /// Il cursore e' nel campo del nome.
    var scrive = false
}

struct DomandaNome: Equatable {
    let id: UUID
    /// Vero se si chiede a testo pronto, falso appena fermata la registrazione.
    let trascritta: Bool
}

/// Pillola in alto a destra mentre si registra una riunione: tempo, voci, muto e pausa.
/// Piccola; col puntatore sopra si allarga verso sinistra e mostra i comandi. Si trascina, e ricorda dove.
/// Non prende mai il fuoco: la chiamata resta l'app attiva.
/// A registrazione finita chiede il nome: li' prende la tastiera solo se ci si clicca dentro.
@MainActor
final class PillolaRiunione {
    let modello = ModelloPillola()
    private let riunioni: CoordinatoreRiunioni
    private let rinomina: (UUID, String) -> Void
    private let pannello: PannelloPillola
    private var chiusura: Task<Void, Never>?
    /// L'ultima riunione registrata: a quella si chiede il nome quando si ferma.
    private var ultima: UUID?
    private var sopra = false
    private var scadenza: Task<Void, Never>?
    /// Senza puntatore sopra e senza cursore nel campo, la domanda del nome se ne va da sola.
    private static let attesaDomanda: Duration = .seconds(20)
    private var spostamento: (any NSObjectProtocol)?
    /// Vero mentre la pillola cambia misura: lo spostamento non e' della persona e non si salva.
    private var ridimensiona = false

    static let altezza: CGFloat = 40
    /// Prima che il contenuto dica la sua misura.
    static let larghezzaIniziale: CGFloat = 130
    static let margine: CGFloat = 12
    private static let chiaveAngolo = "pillolaRiunione.angolo"
    /// Dopo l'uscita del puntatore resta aperta ancora un attimo: chi passa per sbaglio non la vede richiudersi a scatti.
    private static let attesaChiusura: Duration = .milliseconds(700)

    init(riunioni: CoordinatoreRiunioni, rinomina: @escaping (UUID, String) -> Void) {
        self.riunioni = riunioni
        self.rinomina = rinomina
        pannello = PannelloPillola(contentRect: NSRect(x: 0, y: 0, width: Self.larghezzaIniziale, height: Self.altezza),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        pannello.isFloatingPanel = true
        pannello.level = .statusBar
        pannello.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        pannello.isOpaque = false
        pannello.backgroundColor = .clear
        pannello.hasShadow = false
        pannello.hidesOnDeactivate = false
        pannello.isReleasedWhenClosed = false
        pannello.animationBehavior = .none

        let vista = VistaPillolaHost(rootView: VistaPillola(modello: modello, riunioni: riunioni,
                                                            azione: { [weak self] in self?.esegui($0) },
                                                            misura: { [weak self] in self?.cambiaLarghezza($0) }))
        vista.sizingOptions = []
        vista.suEntrata = { [weak self] in self?.sopra = true; self?.apri() }
        vista.suUscita = { [weak self] in self?.sopra = false; self?.chiudiTraPoco() }
        pannello.contentView = vista

        spostamento = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: pannello,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.salvaAngolo() }
        }
    }

    func segui(_ stato: StatoRiunioni) {
        switch stato {
        case .registra(let r), .chiedeFine(let r):
            let nuova = modello.riunione?.id != r.id
            modello.riunione = r
            ultima = r.id
            if nuova {
                chiudiDomanda()
                mostra()
            }
        default:
            nascondi()
        }
    }

    enum Azione { case pausa, riprendi, segna, ferma, elimina, confermaElimina, annullaElimina, confermaNome, saltaNome }

    private func esegui(_ azione: Azione) {
        switch azione {
        case .pausa: riunioni.pausa()
        case .riprendi: riunioni.riprendi()
        case .segna:
            riunioni.segna()
            modello.segnato = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                self.modello.segnato = false
            }
        case .ferma: riunioni.ferma()
        case .elimina:
            modello.confermaElimina = true
        case .confermaElimina:
            modello.confermaElimina = false
            riunioni.scarta()
        case .annullaElimina:
            modello.confermaElimina = false
        case .confermaNome:
            if let domanda = modello.domanda, Riunione.nomePulito(modello.testoNome) != nil {
                rinomina(domanda.id, modello.testoNome)
            }
            chiudiDomanda()
        case .saltaNome:
            chiudiDomanda()
        }
    }

    // MARK: nome

    /// Appena salvata la riunione che si stava registrando. Se e' stata scartata o era troppo corta non c'e' piu', e non si chiede.
    func chiediNomeDopoLaRegistrazione() {
        guard let ultima, let r = riunioni.riunioni.first(where: { $0.id == ultima }) else { return }
        chiediNome(r, trascritta: false)
    }

    /// Mostra il campo del nome, gia' riempito se il calendario ne ha proposto uno. Mentre si registra non si chiede.
    func chiediNome(_ riunione: Riunione, trascritta: Bool) {
        guard modello.riunione == nil else { return }
        modello.domanda = DomandaNome(id: riunione.id, trascritta: trascritta)
        modello.testoNome = riunione.nome ?? ""
        modello.scrive = false
        pannello.puoPrendereLaTastiera = true
        posiziona()
        pannello.orderFrontRegardless()
        scadenza?.cancel()
        scadenza = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.attesaDomanda)
                guard !Task.isCancelled else { return }
                if self.sopra || self.modello.scrive { continue }
                self.chiudiDomanda()
                return
            }
        }
    }

    private func chiudiDomanda() {
        scadenza?.cancel()
        scadenza = nil
        guard modello.domanda != nil else { return }
        modello.domanda = nil
        modello.scrive = false
        pannello.puoPrendereLaTastiera = false
        if modello.riunione == nil { pannello.orderOut(nil) }
    }

    // MARK: pannello

    private func mostra() {
        modello.aperta = false
        modello.confermaElimina = false
        posiziona()
        pannello.orderFrontRegardless()
    }

    private func nascondi() {
        chiusura?.cancel()
        modello.riunione = nil
        modello.aperta = false
        modello.confermaElimina = false
        // La domanda del nome usa lo stesso pannello: se c'e', resta.
        if modello.domanda == nil { pannello.orderOut(nil) }
    }

    private func apri() {
        chiusura?.cancel()
        guard modello.riunione != nil, !modello.aperta else { return }
        modello.aperta = true
    }

    private func chiudiTraPoco() {
        chiusura?.cancel()
        chiusura = Task {
            try? await Task.sleep(for: Self.attesaChiusura)
            guard !Task.isCancelled else { return }
            self.modello.aperta = false
            self.modello.confermaElimina = false
        }
    }

    /// Il pannello prende la larghezza della pillola: niente zone vuote che aprono i comandi o tagliano il tempo.
    /// Il bordo destro resta fermo; se a sinistra manca spazio la pillola rientra nello schermo.
    private func cambiaLarghezza(_ misura: CGFloat) {
        let larghezza = ceil(misura)
        guard larghezza > 0, abs(larghezza - pannello.frame.width) >= 0.5 else { return }
        var cornice = pannello.frame
        let destra = cornice.maxX
        cornice.size = NSSize(width: larghezza, height: Self.altezza)
        cornice.origin.x = destra - larghezza
        if let schermo = pannello.screen ?? NSScreen.main {
            let area = schermo.visibleFrame
            cornice.origin.x = min(max(cornice.origin.x, area.minX), area.maxX - larghezza)
        }
        ridimensiona = true
        pannello.setFrame(cornice, display: true)
        ridimensiona = false
    }

    /// L'angolo in alto a destra salvato, se sta ancora su uno schermo; altrimenti in alto a destra dello schermo principale.
    private func posiziona() {
        var angolo: NSPoint?
        if let salvato = UserDefaults.standard.array(forKey: Self.chiaveAngolo) as? [Double], salvato.count == 2 {
            let punto = NSPoint(x: salvato[0], y: salvato[1])
            let dentro = NSRect(x: punto.x - Self.larghezzaIniziale, y: punto.y - Self.altezza,
                                width: Self.larghezzaIniziale, height: Self.altezza)
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(dentro) }) { angolo = punto }
        }
        if angolo == nil, let schermo = NSScreen.screens.first {
            let area = schermo.visibleFrame
            angolo = NSPoint(x: area.maxX - Self.margine, y: area.maxY - Self.margine)
        }
        guard let angolo else { return }
        ridimensiona = true
        pannello.setFrame(NSRect(x: angolo.x - pannello.frame.width, y: angolo.y - Self.altezza,
                                 width: pannello.frame.width, height: Self.altezza), display: true)
        ridimensiona = false
    }

    private func salvaAngolo() {
        guard !ridimensiona, pannello.isVisible else { return }
        let cornice = pannello.frame
        UserDefaults.standard.set([Double(cornice.maxX), Double(cornice.maxY)], forKey: Self.chiaveAngolo)
    }
}

/// Mentre si registra non diventa mai finestra chiave: il fuoco resta all'app della chiamata.
/// Per scrivere il nome puo' prendere la tastiera, senza attivare Voce.
private final class PannelloPillola: NSPanel {
    var puoPrendereLaTastiera = false
    override var canBecomeKey: Bool { puoPrendereLaTastiera }
    override var canBecomeMain: Bool { false }
}

/// Clic validi anche senza fuoco, e avvisi di entrata e uscita del puntatore anche con un'altra app attiva.
private final class VistaPillolaHost<Contenuto: View>: NSHostingView<Contenuto> {
    var suEntrata: (() -> Void)?
    var suUscita: (() -> Void)?
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let nuova = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                   owner: self, userInfo: nil)
        addTrackingArea(nuova)
        area = nuova
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        suEntrata?()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        suUscita?()
    }
}

private struct VistaPillola: View {
    @Bindable var modello: ModelloPillola
    @FocusState private var nelCampo: Bool
    let riunioni: CoordinatoreRiunioni
    let azione: (PillolaRiunione.Azione) -> Void
    let misura: (CGFloat) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            if modello.riunione != nil || modello.domanda != nil {
                Group {
                    if let riunione = modello.riunione {
                        contenuto(riunione)
                    } else if let domanda = modello.domanda {
                        campoNome(domanda)
                    }
                }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: PillolaRiunione.altezza - 4)
                    .background(Capsule().fill(.black.opacity(0.82)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
                    .gesture(WindowDragGesture())
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { misura($0) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Il pannello non e' mai attivo: senza questo i pulsanti sembrerebbero spenti.
        .environment(\.appearsActive, true)
    }

    @ViewBuilder private func contenuto(_ riunione: Riunione) -> some View {
        HStack(spacing: 10) {
            if modello.aperta {
                if modello.confermaElimina {
                    Text("Eliminare?")
                    Button("No") { azione(.annullaElimina) }
                    Button("Elimina") { azione(.confermaElimina) }
                        .foregroundStyle(.red)
                } else {
                    comandi
                }
                Divider().frame(height: 18).overlay(.white.opacity(0.3))
            }
            stato(riunione)
        }
        .buttonStyle(.plain)
    }

    /// «Come la chiamo?»: Invio salva, Esc o la croce lasciano il nome com'e'.
    private func campoNome(_ domanda: DomandaNome) -> some View {
        HStack(spacing: 8) {
            LogoVoce().fill(Color.vermiglio).frame(width: 11, height: 15)
            Text((domanda.trascritta ? "Trascritta" : "Salvata").loc).foregroundStyle(.white.opacity(0.6))
            TextField("", text: $modello.testoNome, prompt: Text("Come la chiamo?").foregroundStyle(.white.opacity(0.45)))
                .textFieldStyle(.plain)
                .frame(width: 200)
                .focused($nelCampo)
                .onSubmit { azione(.confermaNome) }
                .onExitCommand { azione(.saltaNome) }
                .onChange(of: nelCampo) { _, dentro in modello.scrive = dentro }
                .accessibilityLabel("Nome della riunione")
            pulsante("checkmark", "Salva il nome") { azione(.confermaNome) }
            pulsante("xmark", "Lascia così") { azione(.saltaNome) }
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
    }

    private var comandi: some View {
        HStack(spacing: 12) {
            if riunioni.inPausa {
                pulsante("play.fill", "Riprendi") { azione(.riprendi) }
            } else {
                pulsante("pause.fill", "Pausa") { azione(.pausa) }
            }
            pulsante("bookmark.fill", "Segna questo momento") { azione(.segna) }
            pulsante("stop.fill", "Ferma e salva") { azione(.ferma) }
            pulsante("trash.fill", "Elimina la registrazione") { azione(.elimina) }
        }
    }

    private func pulsante(_ simbolo: String, _ nome: String, _ fai: @escaping () -> Void) -> some View {
        Button(action: fai) {
            Image(systemName: simbolo)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .help(nome.loc)
        .accessibilityLabel(nome.loc)
    }

    /// Pallino o pausa, voci, tempo, muto. Si aggiorna dieci volte al secondo solo mentre si vede.
    private func stato(_ riunione: Riunione) -> some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { contesto in
            HStack(spacing: 8) {
                if riunioni.inPausa {
                    Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                } else {
                    LogoVoce().fill(Color.vermiglio).frame(width: 11, height: 15)
                }
                BarreLivello(livello: max(riunioni.controllo.livello(.microfono), riunioni.controllo.livello(.sistema)))
                if modello.segnato {
                    Text("Segnato")
                } else {
                    Text(Self.tempo(contesto.date.timeIntervalSince(riunione.inizio))).monospacedDigit()
                }
                if riunioni.sospettoMuto {
                    Button("Ti sento: registra la mia voce") { riunioni.registraComunque() }
                        .foregroundStyle(Color.brace)
                        .help("Staysaid ti legge in muto nella chiamata, ma sente la tua voce. Premi se non sei in muto.")
                } else if riunioni.inMuto == true {
                    Image(systemName: "mic.slash.fill").foregroundStyle(.white.opacity(0.7))
                        .help("Sei in muto: la tua voce non si registra")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel((riunioni.inPausa ? "Registrazione in pausa" : "Registrazione in corso").loc)
    }

    static func tempo(_ secondi: TimeInterval) -> String {
        let s = max(0, Int(secondi))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

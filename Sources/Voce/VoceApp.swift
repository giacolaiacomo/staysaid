import AppKit
import SwiftUI
import VoceCore

@main
struct VoceApp: App {
    @NSApplicationDelegateAdaptor(Delegato.self) private var delegato

    var body: some Scene {
        MenuBarExtra {
            PannelloMenu(coordinatore: delegato.ambiente.coordinatore, riunioni: delegato.ambiente.riunioni,
                     trascrizione: delegato.ambiente.trascrizione,
                     apri: { delegato.finestra.mostra(sezione: $0) },
                     applica: { delegato.ambiente.applicaScelte() })
        } label: {
            IconaStato(stato: delegato.ambiente.coordinatore.stato,
                       riunione: delegato.ambiente.riunioni?.stato.staRegistrando ?? false)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class Delegato: NSObject, NSApplicationDelegate {
    /// Before mounting anything, a second copy of Staysaid quits.
    private(set) lazy var ambiente: Ambiente = {
        if Anteprime.richieste == nil {
            IstanzaUnica.esciSeGiaAperta()
            Trasloco.esegui()
        }
        return Ambiente()
    }()
    private(set) lazy var finestra = FinestraPrincipale(ambiente: ambiente)
    private lazy var menuDestro = MenuDestro(ambiente: ambiente, finestra: finestra)

    /// The address that launched the app arrives before launch is over: it waits until everything is mounted.
    private var avviato = false
    private var inAttesa: ComandoEsterno?

    func applicationWillFinishLaunching(_ notification: Notification) {
        if Anteprime.richieste != nil { return }
        IstanzaUnica.esciSeGiaAperta()
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(riceviIndirizzo(_:risposta:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    /// A `staysaid://` address opened from outside; anything unknown does nothing.
    @objc private func riceviIndirizzo(_ event: NSAppleEventDescriptor, risposta: NSAppleEventDescriptor) {
        guard let testo = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: testo), let comando = ComandoEsterno(url: url) else { return }
        guard avviato else {
            inAttesa = comando
            return
        }
        esegui(comando)
    }

    func esegui(_ comando: ComandoEsterno) {
        if comando.vuoleIlPermesso && !Scelte.comandiEsterni {
            ambiente.indicatore.avviso("Comandi da fuori spenti: si accendono in Impostazioni › Avanzate".loc,
                                       errore: true, per: .seconds(4))
            return
        }
        switch comando {
        case .apri(let sezione):
            finestra.mostra(sezione: sezione)
        case .dettatura(let azione):
            let coordinatore = ambiente.coordinatore
            switch coordinatore.stato {
            case .ferma, .errore: if azione != .ferma { coordinatore.tocco() }
            case .registra: if azione != .avvia { coordinatore.tocco() }
            case .trascrive: if azione == .alterna { coordinatore.tocco() }
            }
        case .riunione(let azione):
            guard let riunioni = ambiente.riunioni else { return }
            switch riunioni.stato {
            case .nessuna: if azione != .ferma { riunioni.avviaAMano() }
            case .chiede: if azione != .ferma { riunioni.rispondi(registra: true) }
            case .registra: if azione != .avvia { riunioni.ferma() }
            case .chiedeFine: if azione != .avvia { riunioni.rispondiFine(ferma: true) }
            case .avvio, .chiude: break
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Even when launched outside the bundle: no Dock icon.
        NSApp.setActivationPolicy(.accessory)
        if let cartella = Anteprime.richieste {
            Task {
                await Anteprime.rendi(in: cartella)
                if CommandLine.arguments.contains("--misura") { await finestra.provaMisura() }
                exit(0)
            }
            return
        }
        ambiente.avvia()
        menuDestro.installa()
        Aggiornamenti.avvia()
        // First launch: with no models the window opens by itself on the setup screen.
        let riapri = UserDefaults.standard.bool(forKey: "riapriFinestra")
        UserDefaults.standard.removeObject(forKey: "riapriFinestra")
        if ambiente.preparazione.aperta || riapri { finestra.mostra() }
        avviato = true
        if let comando = inAttesa {
            inAttesa = nil
            esegui(comando)
        }
    }

    /// With a meeting open, quit only after closing the files; then stop the engines. 5 seconds at most.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let ambiente = ambiente
        let risposta = RispostaUscita()
        Task {
            if let riunioni = ambiente.riunioni, riunioni.stato.haFileAperti {
                await riunioni.fermaEAttendi()
            }
            await ambiente.chiudiMotori()
            risposta.esci()
        }
        Task {
            try? await Task.sleep(for: .seconds(5))
            risposta.esci()
        }
        return .terminateLater
    }
}

/// Replies to the quit request only once, whoever gets there first.
@MainActor
private final class RispostaUscita {
    private var data = false

    func esci() {
        guard !data else { return }
        data = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}

extension StatoRiunioni {
    /// A meeting is being recorded: the icon shows it.
    var staRegistrando: Bool {
        switch self {
        case .registra, .chiedeFine: true
        case .nessuna, .chiede, .avvio, .chiude: false
        }
    }

    /// There are files to close before quitting.
    var haFileAperti: Bool {
        switch self {
        case .avvio, .registra, .chiedeFine, .chiude: true
        case .nessuna, .chiede: false
        }
    }

    var riunioneInCorso: Riunione? {
        switch self {
        case .registra(let r), .chiedeFine(let r): r
        case .nessuna, .chiede, .avvio, .chiude: nil
        }
    }
}

/// The window is AppKit's: with `openWindow` an app without a Dock icon left it behind the others on first click.
@MainActor
final class FinestraPrincipale: NSObject, NSWindowDelegate {
    private let ambiente: Ambiente
    private var finestra: NSWindow?

    init(ambiente: Ambiente) { self.ambiente = ambiente }

    /// With a name («impostazioni», «riunioni»…) the window opens on that section.
    func mostra(sezione: String? = nil) {
        let f = finestra ?? crea()
        finestra = f
        if f.isMiniaturized { f.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        f.makeKeyAndOrderFront(nil)
        // In front even if macOS doesn't grant activation right away.
        f.orderFrontRegardless()
        if let sezione { NotificationCenter.default.post(name: .apriSezione, object: sezione) }
    }

    private func crea() -> NSWindow {
        // The view sets no limits on the window: without this SwiftUI imposes the content's minimum, ideal and maximum
        // size, which changes with each section, so the window resizes itself and can't go full screen.
        let ospite = NSHostingView(rootView: FinestraVoce(ambiente: ambiente))
        ospite.sizingOptions = []
        let f = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660), styleMask: [.titled], backing: .buffered, defer: false)
        f.contentView = ospite
        f.title = "Staysaid"
        f.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // Transparent title bar: the three traffic lights sit on top of the sidebar.
        f.titlebarAppearsTransparent = true
        f.titleVisibility = .hidden
        f.isMovableByWindowBackground = true
        f.appearance = NSAppearance(named: .aqua)
        f.backgroundColor = NSColor(srgbRed: 0xF4 / 255, green: 0xF0 / 255, blue: 0xEA / 255, alpha: 1)
        f.isReleasedWhenClosed = false
        f.collectionBehavior.insert(.moveToActiveSpace)
        f.setContentSize(NSSize(width: 980, height: 660))
        f.contentMinSize = NSSize(width: 860, height: 540)
        f.center()
        // New name: position and size saved by earlier windows no longer apply.
        f.setFrameAutosaveName("Staysaid.colonne")
        f.delegate = self
        return f
    }

    /// Previews only: opens the real window, switches section and enlarges it, printing the size at each step.
    func provaMisura() async {
        mostra()
        guard let f = finestra else { return }
        func riga(_ cosa: String) { print("MISURA \(cosa): \(Int(f.frame.width))x\(Int(f.frame.height))") }
        try? await Task.sleep(for: .milliseconds(600))
        riga("apertura")
        for sezione in ["riunioni", "impostazioni", "dettature", "dizionario", "impostazioni", "riunioni"] {
            NotificationCenter.default.post(name: .apriSezione, object: sezione)
            try? await Task.sleep(for: .milliseconds(600))
            riga(sezione)
        }
        f.zoom(nil)
        try? await Task.sleep(for: .milliseconds(800))
        let schermo = f.screen?.visibleFrame.size ?? .zero
        riga("ingrandita (schermo \(Int(schermo.width))x\(Int(schermo.height)))")
        f.zoom(nil)
        f.close()
    }

    /// Once closed, the window is thrown away: its views must not work for nothing.
    func windowWillClose(_ notification: Notification) {
        finestra?.contentView = nil
        finestra = nil
    }
}

private struct IconaStato: View {
    let stato: StatoDettatura
    let riunione: Bool

    var body: some View {
        switch stato {
        case .ferma: Image(nsImage: GlifoBarra.immagine(registra: riunione, attenuato: false))
        case .registra: Image(nsImage: GlifoBarra.immagine(registra: true, attenuato: false))
        case .trascrive: Image(nsImage: GlifoBarra.immagine(registra: riunione, attenuato: true))
        case .errore: Image(systemName: "exclamationmark.triangle")
        }
    }
}


extension Notification.Name {
    /// Asks the window to switch to a section; the object is its name.
    static let apriSezione = Notification.Name("staysaid.apriSezione")
}

/// The menu that opens on right click on the menu bar icon.
/// `MenuBarExtra` only gets left clicks: the right one is caught here, by watching clicks on the bar's window.
@MainActor
final class MenuDestro: NSObject {
    private let ambiente: Ambiente
    private let finestra: FinestraPrincipale
    private var ascolto: Any?

    init(ambiente: Ambiente, finestra: FinestraPrincipale) {
        self.ambiente = ambiente
        self.finestra = finestra
    }

    func installa() {
        guard ascolto == nil else { return }
        ascolto = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] evento in
            guard let self, let finestra = evento.window, finestra.className.contains("StatusBar"),
                  let vista = finestra.contentView else { return evento }
            self.menu().popUp(positioning: nil, at: NSPoint(x: 0, y: vista.bounds.height + 6), in: vista)
            return nil
        }
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        let registra = if case .registra = ambiente.coordinatore.stato { true } else { false }
        menu.addItem(voce((registra ? "Ferma dettatura" : "Avvia dettatura").loc, #selector(dettatura)))
        if let riunioni = ambiente.riunioni {
            switch riunioni.stato {
            case .registra, .chiedeFine: menu.addItem(voce("Ferma e salva".loc, #selector(riunione)))
            case .nessuna, .chiede: menu.addItem(voce("Registra riunione".loc, #selector(riunione)))
            case .avvio, .chiude: break
            }
        }
        menu.addItem(.separator())
        menu.addItem(voce("Apri Staysaid".loc, #selector(apri)))
        menu.addItem(voce("Impostazioni…".loc, #selector(impostazioni), tasto: ","))
        if Aggiornamenti.disponibili { menu.addItem(voce("Cerca aggiornamenti…".loc, #selector(aggiorna))) }
        menu.addItem(voce("Segnala un problema…".loc, #selector(segnala)))
        menu.addItem(.separator())
        menu.addItem(voce("Esci da Staysaid".loc, #selector(esci), tasto: "q"))
        return menu
    }

    private func voce(_ titolo: String, _ azione: Selector, tasto: String = "") -> NSMenuItem {
        let voce = NSMenuItem(title: titolo, action: azione, keyEquivalent: tasto)
        voce.target = self
        return voce
    }

    @objc private func dettatura() { ambiente.coordinatore.tocco() }

    @objc private func riunione() {
        guard let riunioni = ambiente.riunioni else { return }
        switch riunioni.stato {
        case .nessuna: riunioni.avviaAMano()
        case .chiede: riunioni.rispondi(registra: true)
        case .registra: riunioni.ferma()
        case .chiedeFine: riunioni.rispondiFine(ferma: true)
        case .avvio, .chiude: break
        }
    }

    @objc private func apri() { finestra.mostra() }
    @objc private func impostazioni() { finestra.mostra(sezione: "impostazioni") }
    @objc private func segnala() { finestra.mostra(sezione: "aiuto") }
    @objc private func aggiorna() { Aggiornamenti.controlla() }
    @objc private func esci() { NSApp.terminate(nil) }
}

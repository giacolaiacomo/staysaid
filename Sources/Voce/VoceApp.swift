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
    /// Prima di montare qualcosa, una seconda copia di Voce esce.
    private(set) lazy var ambiente: Ambiente = {
        if Anteprime.richieste == nil {
            IstanzaUnica.esciSeGiaAperta()
            Trasloco.esegui()
        }
        return Ambiente()
    }()
    private(set) lazy var finestra = FinestraPrincipale(ambiente: ambiente)
    private lazy var menuDestro = MenuDestro(ambiente: ambiente, finestra: finestra)

    func applicationWillFinishLaunching(_ notification: Notification) {
        if Anteprime.richieste != nil { return }
        IstanzaUnica.esciSeGiaAperta()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Anche lanciata fuori dal pacchetto: niente icona nel Dock.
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
        // Primo avvio: senza modelli la finestra si apre da sola sulla preparazione.
        let riapri = UserDefaults.standard.bool(forKey: "riapriFinestra")
        UserDefaults.standard.removeObject(forKey: "riapriFinestra")
        if ambiente.preparazione.aperta || riapri { finestra.mostra() }
    }

    /// Con una riunione aperta si esce solo dopo aver chiuso i file; poi si fermano i motori. Al massimo 5 secondi.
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

/// Risponde all'uscita una volta sola, chiunque arrivi prima.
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
    /// Si sta registrando una riunione: l'icona lo mostra.
    var staRegistrando: Bool {
        switch self {
        case .registra, .chiedeFine: true
        case .nessuna, .chiede, .avvio, .chiude: false
        }
    }

    /// Ci sono file da chiudere prima di uscire.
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

/// La finestra e' di AppKit: con `openWindow` un'app senza Dock al primo clic la lasciava dietro alle altre.
@MainActor
final class FinestraPrincipale: NSObject, NSWindowDelegate {
    private let ambiente: Ambiente
    private var finestra: NSWindow?

    init(ambiente: Ambiente) { self.ambiente = ambiente }

    /// Con un nome («impostazioni», «riunioni»…) la finestra si apre su quella sezione.
    func mostra(sezione: String? = nil) {
        let f = finestra ?? crea()
        finestra = f
        if f.isMiniaturized { f.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        f.makeKeyAndOrderFront(nil)
        // Davanti anche se macOS non concede subito l'attivazione.
        f.orderFrontRegardless()
        if let sezione { NotificationCenter.default.post(name: .apriSezione, object: sezione) }
    }

    private func crea() -> NSWindow {
        // La vista non mette limiti alla finestra: senza questo SwiftUI le impone la misura minima, ideale e massima
        // del contenuto, che cambia a ogni sezione, e la finestra si allarga e si stringe da sola e non si ingrandisce a tutto schermo.
        let ospite = NSHostingView(rootView: FinestraVoce(ambiente: ambiente))
        ospite.sizingOptions = []
        let f = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660), styleMask: [.titled], backing: .buffered, defer: false)
        f.contentView = ospite
        f.title = "Staysaid"
        f.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // Barra del titolo trasparente: i tre pallini stanno sopra la barra laterale.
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
        // Nome nuovo: posizione e misura salvate dalle finestre di prima non valgono piu'.
        f.setFrameAutosaveName("Vocely.colonne")
        f.delegate = self
        return f
    }

    /// Solo per le anteprime: apre la finestra vera, cambia sezione e la ingrandisce, e stampa la misura a ogni passo.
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

    /// Chiusa, la finestra si butta: le sue viste non devono lavorare a vuoto.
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
    /// Chiede alla finestra di passare a una sezione; l'oggetto e' il suo nome.
    static let apriSezione = Notification.Name("vocely.apriSezione")
}

/// Il menu che si apre con il tasto destro sull'icona nella barra dei menu.
/// `MenuBarExtra` sente solo il clic sinistro: il destro si prende qui, guardando i clic sulla finestra della barra.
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

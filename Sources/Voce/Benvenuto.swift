import AVFoundation
import AppKit
import ApplicationServices
import Observation
import EventKit
import ServiceManagement
import SwiftUI
import VoceCore

/// Downloads the models on first launch and tells the window when Staysaid is ready.
@MainActor @Observable
final class Preparazione {
    enum Stato: Equatable { case daFare, inCorso, errore(String), fatto }

    private(set) var stato: Stato
    private(set) var scaricati: Int64 = 0
    /// True as long as the welcome screen must stay: it closes with «Inizia».
    private(set) var aperta: Bool
    let totale: Int64
    @ObservationIgnored private let modelli: [ModelloRemoto]
    @ObservationIgnored private var lavoro: Task<Void, Never>?

    init(modelli: [ModelloRemoto]) {
        self.modelli = modelli
        totale = modelli.reduce(0) { $0 + $1.byte }
        let mancano = modelli.contains { !$0.presente }
        stato = mancano ? .daFare : .fatto
        // The flow also comes back later, if something Staysaid can't dictate without is missing.
        aperta = Anteprime.richieste == nil && (mancano || !UserDefaults.standard.bool(forKey: Self.chiaveFatto)
            || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized || !AXIsProcessTrusted())
        scaricati = modelli.reduce(0) { $0 + ($1.presente ? $1.byte : ScaricaModelli.dimensione($1.parziale)) }
    }

    var frazione: Double { totale > 0 ? min(1, Double(scaricati) / Double(totale)) : 0 }

    func scarica() {
        guard stato != .inCorso, stato != .fatto else { return }
        stato = .inCorso
        let modelli = modelli
        lavoro = Task {
            do {
                var prima: Int64 = 0
                for modello in modelli {
                    let base = prima
                    try await ScaricaModelli.scarica(modello) { byte in
                        Task { @MainActor [weak self] in
                            guard let self, self.stato == .inCorso else { return }
                            self.scaricati = max(self.scaricati, base + byte)
                        }
                    }
                    prima += modello.byte
                }
                scaricati = totale
                stato = .fatto
            } catch where error is CancellationError || Task.isCancelled {
                // Stopped on purpose: also when the download answers «interrotto» instead of the cancellation.
                stato = .daFare
            } catch {
                stato = .errore(Self.messaggio(error))
            }
        }
    }

    func ferma() {
        lavoro?.cancel()
    }

    private static let chiaveFatto = "percorsoFatto"

    func chiudi() {
        UserDefaults.standard.set(true, forKey: Self.chiaveFatto)
        aperta = false
    }

    /// Reopens the flow from the intro, like on first launch.
    func ricomincia() {
        UserDefaults.standard.set(false, forKey: Self.chiaveFatto)
        aperta = true
    }

    /// False on the very first launch: then the flow starts from the intro.
    var giaFatto: Bool { UserDefaults.standard.bool(forKey: Self.chiaveFatto) }

    private static func messaggio(_ errore: any Error) -> String {
        switch errore as? ErroreScaricamento {
        case .spazio?: "Non c'è abbastanza spazio sul disco: servono circa 3 GB liberi.".loc
        case .contenutoDiverso?: "Il file scaricato non è quello giusto. Riprova: riparte da capo.".loc
        case .risposta(let codice)?: "Il server ha risposto con un errore (%@). Riprova tra poco.".loc(String(codice))
        default: "La connessione si è interrotta. Riprova: riparte da dove era arrivato.".loc
        }
    }
}

/// First launch: intro, then one step per screen up to the first dictation.
struct Benvenuto: View {
    let preparazione: Preparazione

    private enum Passo: Int, CaseIterable { case intro, modelli, microfono, accessibilita, riunioni, guida, pronto }
    private enum ProvaAudio { case daProvare, inCorso, funziona, nonFunziona }

    @State private var passo: Passo
    @State private var partito: Bool
    /// The intro advances on its own: logo, name, tagline, the three things it does, button.
    @State private var fase: Int
    @State private var prova = ""
    @FocusState private var provaAttiva: Bool
    @State private var microfono = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var accessibilita = AXIsProcessTrusted()
    @State private var calendario = CalendarioRiunioni.permesso
    @State private var audio: ProvaAudio = UserDefaults.standard.bool(forKey: "audioChiamateFunziona") ? .funziona : .daProvare
    @State private var login = SMAppService.mainApp.status

    /// `passoIniziale` and `faseIniziale` are for previews: they show a precise point of the flow, frozen.
    init(preparazione: Preparazione, passoIniziale: Int? = nil, faseIniziale: Int = 0) {
        self.preparazione = preparazione
        _passo = State(initialValue: passoIniziale.flatMap(Passo.init(rawValue:)) ?? .intro)
        _fase = State(initialValue: faseIniziale)
        _partito = State(initialValue: passoIniziale != nil)
    }

    /// The last phase of the intro: everything visible.
    private static let fine = 9

    var body: some View {
        GeometryReader { g in
            let colonna = min(300, g.size.width * 0.36)
            // Up to phase 2 vermilion fills the window; then it withdraws to the left and leaves the paper.
            let aperto = passo != .intro || fase >= 3
            ZStack(alignment: .topLeading) {
                Color.carta
                Group {
                    if passo == .intro { presentazione } else { percorso }
                }
                .padding(.leading, colonna)
                Color.vermiglio
                    .frame(width: aperto ? colonna : g.size.width)
                if passo != .intro {
                    pannello.frame(width: colonna)
                }
                segno(in: g.size, colonna: colonna, aperto: aperto)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.carta)
        .task {
            if !partito {
                partito = true
                // Download right away, while the person reads and grants the permissions.
                if preparazione.stato == .daFare { preparazione.scarica() }
                if preparazione.giaFatto { passo = primoDaFare } else { await anima() }
            }
            while !Task.isCancelled {
                microfono = AVCaptureDevice.authorizationStatus(for: .audio)
                accessibilita = AXIsProcessTrusted()
                calendario = CalendarioRiunioni.permesso
                login = SMAppService.mainApp.status
                try? await Task.sleep(for: .seconds(1))
            }
        }
        // A macOS permission dialog, or System Settings, leaves another app in front: with no Dock icon the window looks gone.
        .onChange(of: microfono) { riportaDavanti() }
        .onChange(of: accessibilita) { riportaDavanti() }
        .onChange(of: calendario) { riportaDavanti() }
    }

    private func riportaDavanti() {
        guard let finestra = NSApp.windows.first(where: { $0.delegate is FinestraPrincipale }) else { return }
        NSApp.activate(ignoringOtherApps: true)
        finestra.makeKeyAndOrderFront(nil)
        finestra.orderFrontRegardless()
    }

    /// Why «Inizia» is off, said next to it.
    private var attesa: String {
        switch preparazione.stato {
        case .inCorso: "«Inizia» si accende quando i modelli sono scaricati (%@).".loc("\(Int(preparazione.frazione * 100))%")
        case .daFare: "Scaricamento dei modelli fermo.".loc
        case .errore: "Scaricamento dei modelli interrotto.".loc
        case .fatto: ""
        }
    }

    // MARK: intro

    /// The voice lines cross the window, bend into the S, the vermilion withdraws and the text arrives.
    private func anima() async {
        let passi: [(Duration, Animation)] = [
            (.milliseconds(250), .easeOut(duration: 0.9)),                               // 1: the lines draw themselves
            (.milliseconds(1500), .timingCurve(0.65, 0, 0.35, 1, duration: 0.9)),        // 2: they become the S
            (.milliseconds(1150), .posa(0.95)),                                          // 3: the vermilion withdraws
            (.milliseconds(450), .posa(0.6)), (.milliseconds(220), .posa(0.6)),          // 4, 5: name and tagline
            (.milliseconds(260), .posa(0.6)), (.milliseconds(140), .posa(0.6)), (.milliseconds(140), .posa(0.6)),
            (.milliseconds(260), .posa(0.6)),                                            // 9: button
        ]
        for (n, passo) in passi.enumerated() {
            try? await Task.sleep(for: passo.0)
            if Task.isCancelled || fase >= Self.fine { return }
            withAnimation(passo.1) { fase = n + 1 }
        }
    }

    /// The living mark: large and centered during the intro, then in the column, then small at the top in the steps.
    private func segno(in misura: CGSize, colonna: CGFloat, aperto: Bool) -> some View {
        let centro: CGPoint, larghezza: CGFloat
        if passo != .intro {
            centro = CGPoint(x: 28 + 22, y: 64)
            larghezza = 44
        } else if aperto {
            centro = CGPoint(x: colonna / 2, y: misura.height / 2)
            larghezza = min(168, colonna * 0.56)
        } else {
            centro = CGPoint(x: misura.width / 2, y: misura.height / 2)
            larghezza = 250
        }
        return TimelineView(.animation(paused: fase >= 3 || passo != .intro)) { orologio in
            SegnoVivo(forma: fase >= 2 || passo != .intro ? 1 : 0, traccia: fase >= 1 || passo != .intro ? 1 : 0,
                      centro: centro, larghezza: larghezza,
                      battito: orologio.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600))
                .fill(Color.carta)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var presentazione: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Menu {
                    ForEach(LinguaApp.allCases) { lingua in
                        Button(lingua.nome) {
                            guard lingua != LinguaApp.scelta else { return }
                            lingua.salva()
                            Ambiente.riavvia()
                        }
                    }
                } label: {
                    Label(LinguaApp.scelta.nome, systemImage: "globe").font(.system(size: 12.5, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .comparsa(fase >= 4)
            }
            .padding(.top, 16)
            Spacer(minLength: 16)
            Text(verbatim: "Staysaid")
                .font(Caratteri.titolo(68, peso: 800))
                .tracking(-2)
                .comparsa(fase >= 4)
            Text("Parla. Staysaid scrive.")
                .font(Caratteri.titolo(22, peso: 500))
                .foregroundStyle(Color.grigio)
                .padding(.top, -4)
                .comparsa(fase >= 5)

            VStack(spacing: 0) {
                cosaFa("text.cursor", "Dettatura ovunque",
                       "Premi \(Scelte.tasto.nome), parla, ripremi: il testo compare dove hai il cursore.")
                    .comparsa(fase >= 6)
                Rectangle().fill(Color.filo).frame(height: 1).comparsa(fase >= 7)
                cosaFa("person.2.wave.2", "Riunioni trascritte",
                       "Registra le chiamate e scrive chi ha detto cosa, parola per parola.")
                    .comparsa(fase >= 7)
                Rectangle().fill(Color.filo).frame(height: 1).comparsa(fase >= 8)
                cosaFa("lock.laptopcomputer", "Tutto su questo Mac",
                       "Voce, audio e testi non escono dal computer. Niente account, niente abbonamento.")
                    .comparsa(fase >= 8)
            }
            .frame(maxWidth: 440)
            .padding(.top, 30)

            Button {
                vai(preparazione.giaFatto ? primoDaFare : .modelli)
            } label: {
                HStack(spacing: 8) { Text("Cominciamo"); Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold)) }
            }
            .buttonStyle(PulsantePieno())
            .keyboardShortcut(.defaultAction)
            .comparsa(fase >= 9)
            .padding(.top, 30)
            Spacer(minLength: 16)
        }
        .padding(.leading, 56)
        .padding(.trailing, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // Whoever doesn't want to wait for the animation clicks and sees everything.
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.posa(0.6)) { fase = Self.fine } }
    }

    private func cosaFa(_ icona: String, _ titolo: LocalizedStringKey, _ testo: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: icona)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.vermiglio)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(titolo).font(.system(size: 14.5, weight: .bold))
                Text(testo)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.grigio)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 13)
    }

    // MARK: flow

    /// The vermilion column during the steps: name, list of steps, the download always in view.
    private var pannello: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "Staysaid")
                .font(Caratteri.titolo(22, peso: 800))
                .foregroundStyle(Color.carta)
                .padding(.leading, 62)
                .frame(height: 44)
                .padding(.bottom, 30)
            ForEach(Passo.allCases.dropFirst(), id: \.rawValue) { p in
                let corrente = p == passo
                HStack(spacing: 10) {
                    Image(systemName: p.rawValue < passo.rawValue ? "checkmark" : (corrente ? "arrow.right" : "circle"))
                        .font(.system(size: corrente || p.rawValue < passo.rawValue ? 11 : 7, weight: .bold))
                        .frame(width: 16)
                    Text(nome(p)).font(.system(size: 14, weight: corrente ? .bold : .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.inchiostro)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(corrente ? Color.carta : .clear))
            }
            Spacer(minLength: 12)
            // In the models step the download is already on the right.
            if passo != .modelli { scaricamentoInColonna }
        }
        .padding(.horizontal, 16)
        .padding(.top, 42)
        .padding(.bottom, 22)
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.posa(0.35), value: passo)
    }

    private func nome(_ p: Passo) -> LocalizedStringKey {
        switch p {
        case .intro, .modelli: "Modelli"
        case .microfono: "Microfono"
        case .accessibilita: "Accessibilità"
        case .riunioni: "Riunioni"
        case .guida: "Come si usa"
        case .pronto: "Pronto"
        }
    }

    private var percorso: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 12)
            VStack(alignment: .leading, spacing: 10) {
                Text(titolo)
                    .font(Caratteri.titolo(36, peso: 780))
                    .tracking(-0.8)
                Text(testo)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.grigio)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
                contenuto
            }
            .frame(maxWidth: 470, alignment: .leading)
            .id(passo)
            .transition(.opacity.combined(with: .offset(y: 8)))
            Spacer(minLength: 12)

            HStack {
                Button("Indietro") { vai(Passo(rawValue: passo.rawValue - 1) ?? .intro) }
                    .buttonStyle(.plain)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.grigio)
                Spacer()
                if passo == .pronto {
                    if preparazione.stato != .fatto {
                        Text(attesa)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.inchiostro.opacity(0.65))
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.trailing, 6)
                    }
                    Button("Inizia") { preparazione.chiudi() }
                        .buttonStyle(PulsantePieno())
                        .disabled(preparazione.stato != .fatto)
                        .opacity(preparazione.stato == .fatto ? 1 : 0.4)
                } else {
                    Button((fatto ? "Continua" : "Più tardi").loc) { vai(Passo(rawValue: passo.rawValue + 1) ?? .pronto) }
                        .buttonStyle(PulsantePieno(colore: fatto ? .vermiglio : Color.inchiostro))
                }
            }
            .padding(.bottom, 26)
            .padding(.top, 14)
        }
        .padding(.leading, 56)
        .padding(.trailing, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var titolo: LocalizedStringKey {
        switch passo {
        case .intro, .modelli: "I modelli"
        case .microfono: "Il microfono"
        case .accessibilita: "L'Accessibilità"
        case .riunioni: "Le riunioni"
        case .guida: "Come si usa"
        case .pronto: "Tutto pronto"
        }
    }

    private var testo: LocalizedStringKey {
        switch passo {
        case .intro, .modelli:
            "Staysaid capisce la voce con due modelli che girano su questo Mac. Li scarica una volta sola: \(Self.giga(preparazione.totale))."
        case .microfono:
            "Senza microfono Staysaid non può sentirti."
        case .accessibilita:
            "È il permesso che lascia a Staysaid il tasto e la scrittura. Nelle Impostazioni di macOS accendi Staysaid nella lista."
        case .riunioni:
            "Due permessi in più, solo se vuoi trascrivere le chiamate. Se non ti servono, vai avanti."
        case .guida:
            "Bastano pochi gesti. Li ritrovi nelle Impostazioni, alla voce Dettatura."
        case .pronto:
            "Metti il cursore dove vuoi scrivere e premi \(Scelte.tasto.nome)."
        }
    }

    private var fatto: Bool {
        switch passo {
        case .intro, .modelli, .guida: true
        case .microfono: microfono == .authorized
        case .accessibilita: accessibilita
        case .riunioni: audio == .funziona
        case .pronto: preparazione.stato == .fatto
        }
    }

    /// Whoever returns to the flow restarts from the first missing step.
    private var primoDaFare: Passo {
        if preparazione.stato != .fatto { return .modelli }
        if microfono != .authorized { return .microfono }
        if !accessibilita { return .accessibilita }
        return .riunioni
    }

    private func vai(_ nuovo: Passo) {
        if nuovo == .intro { fase = Self.fine }
        withAnimation(.posa(0.55)) { passo = nuovo }
    }

    // MARK: step content

    @ViewBuilder private var contenuto: some View {
        switch passo {
        case .intro, .modelli:
            VStack(alignment: .leading, spacing: 10) {
                motivi([("waveform", "Uno trasforma la voce in testo, l'altro distingue chi parla nelle riunioni."),
                        ("wifi.slash", "Dopo lo scaricamento Staysaid lavora senza internet.")])
                scaricamento.scheda(margine: 16)
            }
        case .microfono:
            motivi([("checkmark", "Lo ascolta solo mentre detti o registri una riunione: l'icona in alto mostra un pallino."),
                    ("xmark", "Non ascolta mai in sottofondo e non manda l'audio a nessuno.")])
            if microfono == .authorized {
                esito("Microfono consentito")
            } else if microfono == .notDetermined {
                Button("Consenti il microfono") {
                    Task {
                        _ = await AVCaptureDevice.requestAccess(for: .audio)
                        microfono = AVCaptureDevice.authorizationStatus(for: .audio)
                    }
                }
                .buttonStyle(PulsantePieno())
            } else {
                Button("Apri Impostazioni") { apri("Privacy_Microphone") }.buttonStyle(PulsantePieno())
            }
        case .accessibilita:
            motivi([("command", "Serve per sentire il tasto \(Scelte.tasto.nome) da qualunque programma."),
                    ("text.cursor", "Serve per scrivere il testo dettato dove hai il cursore."),
                    ("xmark", "Staysaid non legge quello che scrivi e non guarda lo schermo.")])
            if accessibilita {
                esito("Accessibilità consentita")
            } else {
                Button("Apri Impostazioni") {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    apri("Privacy_Accessibility")
                }
                .buttonStyle(PulsantePieno())
                Text("Staysaid è già accesa nella lista ma qui non cambia? Selezionala, toglila con il tasto «−» e accendila di nuovo.")
                    .font(.system(size: 12.5)).foregroundStyle(Color.grigio).fixedSize(horizontal: false, vertical: true)
            }
        case .riunioni:
            VStack(spacing: 0) {
                riga("Audio delle chiamate",
                     nota: "Per registrare anche le voci degli altri. Sentirai un suono breve di prova. Staysaid registra solo quando glielo dici tu.") {
                    switch audio {
                    case .funziona: spunta
                    case .inCorso: ProgressView().controlSize(.small)
                    case .daProvare, .nonFunziona:
                        Button((audio == .nonFunziona ? "Riprova" : "Consenti").loc) { provaAudio() }
                    }
                }
                Divider().opacity(0.5).padding(.vertical, 10)
                riga("Calendario",
                     nota: "Per dare alla riunione il nome dell'evento in corso. Staysaid legge solo il titolo e non cambia niente.") {
                    if calendario == .fullAccess {
                        spunta
                    } else if calendario == .notDetermined {
                        Button("Consenti") { Task { _ = await CalendarioRiunioni.chiedi(); calendario = CalendarioRiunioni.permesso } }
                    } else {
                        Button("Apri Impostazioni") { apri("Privacy_Calendars") }
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .scheda(margine: 16)
        case .guida:
            VStack(spacing: 0) {
                gesto([Scelte.tasto.nome], "Un tocco per iniziare a dettare, un altro per finire: il testo compare dove hai il cursore.")
                gesto([Scelte.tasto.nome], "Oppure tienilo premuto mentre parli: scrive quando lo lasci.")
                gesto([Scelte.tasto.nome, "×2"], "Due tocchi veloci per finire: nel terminale incolla senza premere Invio.")
                gesto(["esc"], "Annulla la dettatura in corso.")
                gesto(["Riunioni"], "Quando inizia una chiamata Staysaid ti chiede se registrarla. A fine chiamata trovi il testo nella sezione Riunioni.", ultimo: true)
            }
            .scheda(margine: 0)
        case .pronto:
            VStack(spacing: 10) {
                if preparazione.stato == .fatto, microfono == .authorized, accessibilita {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Prova qui").font(.system(size: 13, weight: .bold))
                        TextField("Premi %@, di' una frase, ripremi".loc(Scelte.tasto.nome), text: $prova, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(2...4)
                            .focused($provaAttiva)
                            .onAppear { provaAttiva = true }
                    }
                    .font(.system(size: 14))
                    .scheda(margine: 14)
                }
                VStack(spacing: 0) {
                    riga("Apri Staysaid all'accesso", nota: "Così il tasto è pronto appena accendi il Mac.") {
                        Toggle("", isOn: Binding(get: { login == .enabled }, set: { attivo in
                            if attivo { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                            login = SMAppService.mainApp.status
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
                .scheda(margine: 14)
            }
        }
    }

    /// What a permission is for, and what Staysaid doesn't do with it.
    private func motivi(_ righe: [(String, LocalizedStringKey)]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(righe.enumerated()), id: \.offset) { _, r in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: r.0)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(r.0 == "xmark" ? Color.inchiostro.opacity(0.5) : Color.vermiglio)
                        .frame(width: 18)
                    Text(r.1).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .font(.system(size: 13.5))
        .scheda(margine: 14)
    }

    private func gesto(_ tasti: [String], _ testo: LocalizedStringKey, ultimo: Bool = false) -> some View {
        VStack(spacing: 0) {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(Array(tasti.enumerated()), id: \.offset) { _, t in
                    Tasto(nome: t.loc)
                }
            }
            .frame(width: 170, alignment: .leading)
            Text(testo)
                .font(.system(size: 13))
                .foregroundStyle(Color.inchiostro.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        if !ultimo { Rectangle().fill(Color.filo).frame(height: 1).padding(.leading, 14) }
        }
    }

    @ViewBuilder private var scaricamento: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch preparazione.stato {
            case .daFare:
                HStack {
                    Text("Scaricamento fermo.").foregroundStyle(Color.inchiostro.opacity(0.65))
                    Spacer()
                    Button((preparazione.scaricati > 0 ? "Riprendi" : "Scarica").loc) { preparazione.scarica() }
                }
            case .inCorso:
                ProgressView(value: preparazione.frazione).tint(.vermiglio)
                HStack {
                    Text("\(Self.giga(preparazione.scaricati)) di \(Self.giga(preparazione.totale)). Intanto puoi continuare.")
                        .foregroundStyle(Color.inchiostro.opacity(0.65))
                        .monospacedDigit()
                    Spacer()
                    Button("Ferma") { preparazione.ferma() }
                }
            case .errore(let messaggio):
                Text(messaggio).foregroundStyle(Color.vermiglio).fixedSize(horizontal: false, vertical: true)
                Button("Riprova") { preparazione.scarica() }
            case .fatto:
                HStack(spacing: 8) { spunta; Text("Modelli pronti") }
            }
        }
        .font(.system(size: 13.5))
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    /// At the bottom of the column: the model download, visible in every step.
    private var scaricamentoInColonna: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch preparazione.stato {
            case .fatto:
                Label("Modelli pronti", systemImage: "checkmark").font(.system(size: 12.5, weight: .semibold))
            case .errore:
                Text("Scaricamento dei modelli interrotto.").font(.system(size: 12.5, weight: .semibold))
                Button("Riprova") { preparazione.scarica() }.buttonStyle(PulsantePieno(colore: .inchiostro, basso: true))
            case .daFare:
                Text("Scaricamento dei modelli fermo.").font(.system(size: 12.5, weight: .semibold))
                Button("Riprendi") { preparazione.scarica() }.buttonStyle(PulsantePieno(colore: .inchiostro, basso: true))
            case .inCorso:
                HStack {
                    Text("Scarico i modelli").font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text(verbatim: "\(Int(preparazione.frazione * 100))%").font(.system(size: 12.5, weight: .bold)).monospacedDigit()
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.inchiostro.opacity(0.22))
                        Capsule().fill(Color.carta).frame(width: max(5, g.size.width * preparazione.frazione))
                    }
                }
                .frame(height: 5)
            }
        }
        .foregroundStyle(Color.inchiostro)
        .padding(.horizontal, 12)
    }

    private var spunta: some View {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(Color.vermiglio)
    }

    private func esito(_ testo: LocalizedStringKey) -> some View {
        HStack(spacing: 8) { spunta; Text(testo).font(.system(size: 14, weight: .semibold)) }
    }

    private func riga<Destra: View>(_ nome: LocalizedStringKey, nota: LocalizedStringKey,
                                    @ViewBuilder destra: () -> Destra) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(nome).font(.system(size: 14, weight: .semibold))
                Text(nota)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.inchiostro.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            destra()
        }
    }

    private func provaAudio() {
        audio = .inCorso
        Task {
            let funziona = await RegistratoreSistema.provaPermesso()
            audio = funziona ? .funziona : .nonFunziona
            UserDefaults.standard.set(funziona, forKey: "audioChiamateFunziona")
        }
    }

    private static func giga(_ byte: Int64) -> String {
        String(format: "%.1f GB", Double(byte) / 1_000_000_000).replacingOccurrences(of: ".", with: ",")
    }

    private func apri(_ pannello: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pannello)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private extension View {
    /// Enters from below with a fade when `visibile` becomes true.
    func comparsa(_ visibile: Bool) -> some View {
        opacity(visibile ? 1 : 0).offset(y: visibile ? 0 : 10)
    }
}

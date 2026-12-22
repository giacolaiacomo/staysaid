import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VoceCore

/// Suona l'audio di una riunione: le due tracce (la tua voce e quella degli altri) partono insieme.
@MainActor
@Observable
final class Riproduttore {
    private(set) var tempo: TimeInterval = 0
    private(set) var durata: TimeInterval = 0
    private(set) var suona = false
    private(set) var velocita: Float = 1
    @ObservationIgnored private var lettori: [AVAudioPlayer] = []
    @ObservationIgnored private var giro: Task<Void, Never>?

    /// Osservata: la vista deve accorgersi di quando l'audio e' pronto.
    private(set) var disponibile = false

    @ObservationIgnored private var misura: Task<Void, Never>?
    /// Le due tracce mescolate in un file solo, finche' il lettore e' aperto.
    @ObservationIgnored private var mescolato: URL?
    /// Il file da cui tagliare uno spezzone: la traccia unica, o le due mescolate quando sono pronte. Nil nel frattempo.
    private(set) var sorgente: URL?

    func carica(_ file: [URL]) {
        libera()
        lettori = file.compactMap(Self.lettore)
        durata = lettori.map(\.duration).max() ?? 0
        tempo = 0
        disponibile = !lettori.isEmpty
        sorgente = file.count == 1 ? file[0] : nil
        // Con due tracce si prepara un file solo: voci alla pari, e il microfono aperto solo quando parli tu,
        // cosi' gli altri non si sentono due volte (dalle casse rientrano nel microfono). Intanto suonano le tracce cosi' come sono.
        guard let mic = file.first(where: { $0.lastPathComponent.hasPrefix(Traccia.microfono.rawValue) }),
              let sis = file.first(where: { $0.lastPathComponent.hasPrefix(Traccia.sistema.rawValue) }), lettori.count == 2 else { return }
        let uscita = FileManager.default.temporaryDirectory.appendingPathComponent("vocely-ascolto-\(UUID().uuidString).wav")
        mescolato = uscita
        misura = Task { [weak self] in
            let pronto = await Task.detached(priority: .userInitiated) { () -> Bool in
                guard let m = try? MiscelaRiunione.volumi(di: mic), let s = try? MiscelaRiunione.volumi(di: sis) else { return false }
                let esito = MiscelaRiunione.calcola(microfono: m, sistema: s)
                return (try? MiscelaRiunione.mescola(microfono: mic, sistema: sis, esito: esito, in: uscita)) != nil
            }.value
            guard let self, !Task.isCancelled, self.mescolato == uscita, pronto, let nuovo = Self.lettore(uscita) else {
                try? FileManager.default.removeItem(at: uscita)
                return
            }
            // Si passa al file mescolato dal punto in cui si e'.
            let suonava = self.suona
            self.lettori.forEach { $0.stop() }
            self.lettori = [nuovo]
            self.sorgente = uscita
            nuovo.currentTime = min(self.tempo, nuovo.duration)
            if suonava { self.parti() }
        }
    }

    private static func lettore(_ url: URL) -> AVAudioPlayer? {
        guard let lettore = try? AVAudioPlayer(contentsOf: url) else { return nil }
        lettore.enableRate = true
        lettore.prepareToPlay()
        return lettore
    }

    /// Ferma tutto e toglie il file mescolato: l'audio della riunione non resta in giro.
    func libera() {
        ferma()
        misura?.cancel()
        lettori = []
        sorgente = nil
        if let mescolato { try? FileManager.default.removeItem(at: mescolato) }
        mescolato = nil
    }

    func alterna() { if suona { pausa() } else { avvia() } }

    func vai(a secondi: TimeInterval) {
        let punto = min(max(0, secondi), max(0, durata - 0.05))
        tempo = punto
        let suonava = suona
        if suonava { lettori.forEach { $0.pause() } }
        lettori.forEach { $0.currentTime = min(punto, $0.duration) }
        if suonava { parti() }
    }

    /// Salta a un punto e parte: e' il clic su una battuta.
    func ascolta(da secondi: TimeInterval) {
        vai(a: secondi)
        if !suona { avvia() }
    }

    func imposta(velocita nuova: Float) {
        velocita = nuova
        lettori.forEach { $0.rate = nuova }
    }

    func ferma() {
        giro?.cancel()
        lettori.forEach { $0.stop() }
        suona = false
    }

    private func avvia() {
        guard disponibile else { return }
        if tempo >= durata - 0.1 { lettori.forEach { $0.currentTime = 0 }; tempo = 0 }
        parti()
        suona = true
        giro?.cancel()
        giro = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, self.suona else { return }
                if let guida = self.lettori.first(where: \.isPlaying) {
                    self.tempo = guida.currentTime
                } else {
                    self.suona = false
                    self.tempo = self.durata
                    return
                }
            }
        }
    }

    /// Le tracce attive partono allo stesso istante dell'orologio audio.
    private func parti() {
        guard let primo = lettori.first else { return }
        let quando = primo.deviceCurrentTime + 0.05
        for lettore in lettori where lettore.currentTime < lettore.duration - 0.05 {
            lettore.rate = velocita
            lettore.play(atTime: quando)
        }
    }

    private func pausa() {
        lettori.forEach { $0.pause() }
        suona = false
    }
}

/// La trascrizione di una riunione accanto all'elenco: si legge, si cerca, si riascolta da qualunque battuta,
/// si vede chi parla quando e si danno i nomi alle persone.
struct LettoreRiunione: View {
    let riunione: Riunione
    /// Nil nelle anteprime: allora non c'e' audio.
    let riunioni: CoordinatoreRiunioni?
    var trascrizione: TrascrizioneRiunioni? = nil
    var azioni: AzioniRiunione? = nil
    /// Aperto da una ricerca: il punto da mostrare, in secondi.
    var apriA: TimeInterval? = nil
    /// Solo per le anteprime: apre subito la correzione di una battuta.
    var correggiSubito = false
    let chiudi: () -> Void

    /// La battuta che si sta correggendo, con il testo e il nome in bozza.
    @State private var inModifica: Int?
    @State private var bozza = ""
    @State private var bozzaChi = ""
    @FocusState private var scrive: Bool
    @State private var audioNonSalvato = false

    /// La riga a cui portare il testo appena caricato.
    @State private var salto: Int?
    @State private var copiato = false

    @State private var testo = TestoRiunione(righe: [])
    @State private var grezzo = ""
    @State private var caricato = false
    @State private var ricerca = ""
    @State private var soloDi: String?
    @State private var daRinominare: String?
    @State private var nomeNuovo = ""
    @State private var riproduttore = Riproduttore()
    @State private var onda: OndaRiunione?
    /// Per ogni battuta (id della riga) i tempi delle sue parole. Vuoto per le riunioni trascritte prima.
    @State private var tempi: [Int: TempiBattuta] = [:]
    /// Tutte le parole in ordine di tempo: da qui si sa quale si sta ascoltando.
    @State private var passi: [Passo] = []

    private struct Passo { let tempo: TimeInterval; let riga: Int; let parola: Int }

    /// Le voci che il riconoscimento crede di conoscere e che aspettano un si' o un no.
    @State private var proposte: [PropostaVoce] = []

    /// Le proposte si richiedono quando cambia la riunione aperta o il nome di una sua persona.
    private struct ChiaveProposte: Equatable { let riunione: UUID; let persone: [String: String]? }

    private var file: URL? { riunione.testo.map { URL(fileURLWithPath: $0) } }

    /// Un colore per persona, nell'ordine in cui parlano. «Tu» e' sempre il rosso di Staysaid.
    private func colore(_ chi: String, suScuro: Bool = false) -> Color {
        if chi == "Tu" { return suScuro ? .brace : .vermiglio }
        let altri = testo.persone.filter { $0 != "Tu" }
        guard let n = altri.firstIndex(of: chi) else { return suScuro ? .carta : .inchiostro }
        return .persona(n, suScuro: suScuro)
    }

    /// Quanto dura ogni battuta, stimato: il file tiene solo gli inizi.
    private var tratti: [(riga: TestoRiunione.Riga, fine: TimeInterval)] {
        let righe = testo.righe
        let fine = max(riunione.durata, righe.last?.tempo ?? 0)
        return righe.enumerated().map { n, riga in
            // Il file non dice quando una battuta finisce: al piu' fino alla prossima, e non oltre il tempo
            // che serve a dire quel testo (circa dodici caratteri al secondo), cosi' i silenzi restano vuoti.
            if let t = tempi[riga.id] { return (riga, max(t.fine, riga.tempo + 0.5)) }
            let prossima = n + 1 < righe.count ? righe[n + 1].tempo : fine
            return (riga, min(prossima, riga.tempo + max(2, Double(riga.testo.count) / 12)))
        }
    }

    /// Quanta parte del parlato e' di ciascuno, da 0 a 1.
    private var quote: [String: Double] {
        var secondi: [String: Double] = [:]
        for tratto in tratti { if let chi = tratto.riga.chi { secondi[chi, default: 0] += max(0, tratto.fine - tratto.riga.tempo) } }
        let totale = secondi.values.reduce(0, +)
        return totale > 0 ? secondi.mapValues { $0 / totale } : [:]
    }

    private var visibili: [TestoRiunione.Riga] {
        let r = ricerca.trimmingCharacters(in: .whitespaces)
        return testo.righe.filter { riga in
            if let soloDi, riga.chi != soloDi { return false }
            return r.isEmpty || riga.testo.localizedCaseInsensitiveContains(r) || (riga.chi ?? "").localizedCaseInsensitiveContains(r)
        }
    }

    /// La parola che si sta ascoltando: l'ultima cominciata prima del punto di ascolto.
    private var passo: Passo? {
        guard !passi.isEmpty, riproduttore.suona || riproduttore.tempo > 0 else { return nil }
        let t = riproduttore.tempo + 0.05
        var basso = 0, alto = passi.count
        while basso < alto { let m = (basso + alto) / 2; if passi[m].tempo <= t { basso = m + 1 } else { alto = m } }
        return basso > 0 ? passi[basso - 1] : nil
    }

    /// La battuta che si sta ascoltando. Senza i tempi delle parole: l'ultima iniziata prima del punto di ascolto.
    private var corrente: Int? {
        guard riproduttore.suona || riproduttore.tempo > 0 else { return nil }
        if !passi.isEmpty { return passo?.riga }
        return testo.righe.last { $0.tempo <= riproduttore.tempo + 0.2 }?.id
    }

    /// Mette insieme righe del testo e tempi salvati: valgono solo se le battute sono tante quante.
    private func allinea(_ salvati: [TempiBattuta]) {
        let battute = testo.righe.filter { $0.chi != nil }
        guard !salvati.isEmpty, salvati.count == battute.count else { tempi = [:]; passi = []; return }
        var mappa: [Int: TempiBattuta] = [:]
        var tutti: [Passo] = []
        for (riga, t) in zip(battute, salvati) {
            mappa[riga.id] = t
            let parole = riga.testo.split(separator: " ").count
            guard parole > 0, !t.tempi.isEmpty else { continue }
            // Il dizionario puo' aver cambiato il numero di parole: allora si va in proporzione.
            for n in 0..<parole { tutti.append(Passo(tempo: t.tempi[min(t.tempi.count - 1, n * t.tempi.count / parole)], riga: riga.id, parola: n)) }
        }
        tempi = mappa
        passi = tutti.sorted { $0.tempo < $1.tempo }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TornaAlleRiunioni(azione: chiudi)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    TitoloRiunione(riunione: riunione, rinomina: azioni?.rinomina)
                    Text(sottotitolo).font(.system(size: 13)).foregroundStyle(Color.grigio).lineLimit(1)
                }
                Spacer(minLength: 8)
                CampoCerca(testo: $ricerca).frame(width: 190)
                Menu {
                    Button((copiato ? "Copiato: incollalo nell'assistente" : "Copia per ChatGPT o Claude").loc) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(testo.perAssistente(titolo: riunione.titolo, richiesta: Self.richiesta.loc), forType: .string)
                        copiato = true
                    }
                    Button("Copia tutto") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(grezzo, forType: .string)
                    }
                    if let file { Button("Apri il file") { NSWorkspace.shared.open(file) } }
                    if let azioni {
                        Divider()
                        MenuRiunione(azioni: azioni)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.inchiostro)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(.white))
                        .overlay(Circle().strokeBorder(Color.inchiostro.opacity(0.12)))
                        .contentShape(Circle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!caricato)
                .accessibilityLabel("Altre azioni".loc)
            }

            if testo.persone.count > 1 { persone }
            barraAudio
            if caricato, passi.isEmpty, riproduttore.disponibile, !testo.righe.isEmpty, let riprova = azioni?.riprova {
                HStack(spacing: 8) {
                    Image(systemName: "text.word.spacing").foregroundStyle(Color.grigio)
                    Text("Questa riunione è stata trascritta prima che Staysaid seguisse l'audio parola per parola.")
                        .foregroundStyle(Color.grigio)
                    Spacer()
                    Button("Trascrivi di nuovo", action: riprova)
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.vermiglio)
                }
                .font(.system(size: 12.5))
            }
            ForEach(proposte) { proposta in
                avvisoVoce(proposta).transition(.opacity)
            }

            if caricato && testo.righe.isEmpty {
                Text("Nessuna parola riconosciuta.").font(.system(size: 14)).foregroundStyle(Color.grigio).padding(.top, 20)
                Spacer()
            } else if visibili.isEmpty && caricato {
                Text("Nessuna battuta contiene «%@».".loc(ricerca)).font(.system(size: 14)).foregroundStyle(Color.grigio).padding(.top, 20)
                Spacer()
            } else {
                ScrollViewReader { rullo in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(visibili) { riga in
                                rigaTesto(riga).id(riga.id)
                            }
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 28)
                        .padding(.horizontal, 4)
                    }
                    .scrollIndicators(.never)
                    .padding(.horizontal, -4)
                    .onChange(of: salto) { _, riga in
                        guard let riga else { return }
                        rullo.scrollTo(riga, anchor: .center)
                        salto = nil
                    }
                    .onChange(of: corrente) { _, nuova in
                        // Durante l'ascolto il testo segue la voce.
                        guard riproduttore.suona, ricerca.isEmpty, soloDi == nil, let nuova else { return }
                        withAnimation(.posa(0.5)) { rullo.scrollTo(nuova, anchor: .center) }
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 30)
        .task(id: riunione.id) {
            riproduttore.ferma()
            ricerca = ""; soloDi = nil; onda = nil; copiato = false; inModifica = nil
            leggiTesto()
            if correggiSubito, let riga = testo.righe.filter({ $0.chi != nil }).dropFirst().first { correggi(riga) }
            if let riunioni {
                allinea(await riunioni.tempi(per: riunione.id))
                riproduttore.carica(await riunioni.audio(per: riunione.id))
                // Aperto da una ricerca: l'audio e il testo sono gia' sul punto trovato, pronti da ascoltare.
                if let apriA {
                    riproduttore.vai(a: apriA)
                    salto = testo.righe.last { $0.tempo <= apriA }?.id
                }
                onda = await riunioni.onda(per: riunione.id)
            }
        }
        // Un nome cambiato riscrive il file: si rilegge il testo, l'audio resta dov'e'.
        .onChange(of: riunione.persone) { leggiTesto() }
        .onChange(of: riunione.nome) { leggiTesto() }
        // Le proposte di una riunione non devono restare a schermo su un'altra.
        .onChange(of: riunione.id) { proposte = [] }
        .task(id: ChiaveProposte(riunione: riunione.id, persone: riunione.persone)) {
            let nuove = await trascrizione?.proposteVoci(per: riunione.id) ?? []
            if !Task.isCancelled { proposte = nuove }
        }
        .onDisappear { riproduttore.libera() }
        .alert("Audio non salvato".loc, isPresented: $audioNonSalvato) {
            Button("OK") {}
        } message: {
            Text("Staysaid non è riuscito a scrivere il file. Riprova, o scegli un'altra cartella.")
        }
    }

    private var sottotitolo: String {
        let quando = riunione.inizio.formatted(.dateTime.day().month(.wide).year().hour().minute())
        var pezzi = [quando, riunione.durataBreve]
        if riunione.importata == true { pezzi.append("Importata".loc) } else if let app = riunione.app { pezzi.append(app) }
        return pezzi.joined(separator: " · ")
    }

    /// Il riquadro scuro dell'ascolto: comandi sopra, sotto l'onda di tutta la riunione con chi parla quando.
    @ViewBuilder private var barraAudio: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if riproduttore.disponibile {
                    Button { riproduttore.alterna() } label: {
                        Image(systemName: riproduttore.suona ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.inchiostro)
                            .offset(x: riproduttore.suona ? 0 : 1)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(Color.carta))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    // Mentre si corregge una battuta lo spazio e' una lettera, non un comando.
                    .keyboardShortcut(inModifica == nil ? KeyboardShortcut(.space, modifiers: []) : nil)
                    .accessibilityLabel((riproduttore.suona ? "Pausa" : "Ascolta").loc)
                    (Text(verbatim: Self.orologio(riproduttore.tempo)).fontWeight(.bold)
                        + Text(verbatim: " / \(Self.orologio(riproduttore.durata))").foregroundStyle(Color.carta.opacity(0.65)))
                        .monospacedDigit()
                        .foregroundStyle(Color.carta)
                    Spacer()
                    comando("gobackward.15", "Indietro di 15 secondi") { riproduttore.vai(a: riproduttore.tempo - 15) }
                    comando("goforward.15", "Avanti di 15 secondi") { riproduttore.vai(a: riproduttore.tempo + 15) }
                    HStack(spacing: 4) {
                        ForEach([Float(1), 1.5, 2], id: \.self) { v in
                            Button { riproduttore.imposta(velocita: v) } label: {
                                Text(verbatim: v == 1 ? "1×" : (v == 1.5 ? "\(1.5.formatted(.number.locale(Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en"))))×" : "2×"))
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Color.carta)
                                    .padding(.horizontal, 7)
                                    .frame(height: 22)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(riproduttore.velocita == v ? Color.brace : Color.carta.opacity(0.12)))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .accessibilityLabel("Velocità".loc)
                } else {
                    Image(systemName: "speaker.slash").foregroundStyle(Color.carta.opacity(0.72))
                    Text("L'audio di questa riunione non c'è.").foregroundStyle(Color.carta.opacity(0.72))
                    Spacer()
                }
            }
            if let onda, !onda.livelli.isEmpty { lineaDelTempo(onda) }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.inchiostro))
        .shadow(color: Color.inchiostro.opacity(0.2), radius: 12, y: 6)
    }

    private func comando(_ simbolo: String, _ nome: String, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Image(systemName: simbolo)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.carta.opacity(0.85))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(nome.loc)
        .accessibilityLabel(nome.loc)
    }

    /// Tutta la riunione in un'onda: ogni barra ha il colore di chi parla li'. Un clic o un trascinamento portano l'ascolto li'.
    private func lineaDelTempo(_ onda: OndaRiunione) -> some View {
        let durata = max(1, max(riproduttore.durata, riunione.durata))
        let chi = parlanti(barre: onda.livelli.count, durata: durata)
        return GeometryReader { g in
            Onda(livelli: onda.livelli, fatto: riproduttore.disponibile ? riproduttore.tempo / durata : nil) { n in
                if let nome = chi[n] { return colore(nome, suScuro: true).opacity(soloDi != nil && soloDi != nome ? 0.25 : 1) }
                return (onda.tu[n] ? Color.brace : Color.persona(0, suScuro: true)).opacity(soloDi == nil ? 1 : 0.25)
            }
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.white)
                    .frame(width: 2.5, height: g.size.height + 8)
                    .shadow(color: .white.opacity(0.5), radius: 3)
                    .offset(x: g.size.width * min(1, riproduttore.tempo / durata) - 1.25)
                    .opacity(riproduttore.disponibile ? 1 : 0)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { tocco in
                guard riproduttore.disponibile else { return }
                riproduttore.vai(a: durata * min(1, max(0, tocco.location.x / g.size.width)))
            })
        }
        .frame(height: 38)
        .accessibilityLabel("Linea del tempo".loc)
    }

    /// Chi parla al centro di ogni barra, secondo le battute. Nil dove nessuna battuta copre quel momento.
    private func parlanti(barre: Int, durata: TimeInterval) -> [String?] {
        var esito = [String?](repeating: nil, count: barre)
        for tratto in tratti {
            guard let chi = tratto.riga.chi else { continue }
            let da = max(0, Int(tratto.riga.tempo / durata * Double(barre))), a = min(barre - 1, Int(tratto.fine / durata * Double(barre)))
            guard da <= a else { continue }
            for n in da...a where esito[n] == nil || chi != "Tu" { esito[n] = chi }
        }
        return esito
    }

    /// Le persone della riunione: quanto ha parlato ciascuna, un clic per leggere solo lei, la matita per darle un nome.
    private var persone: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(testo.persone, id: \.self) { chi in
                    let scelta = soloDi == chi
                    HStack(spacing: 6) {
                        Button { soloDi = scelta ? nil : chi } label: {
                            HStack(spacing: 6) {
                                Text(verbatim: String(chi.nomeMostrato.prefix(1)).uppercased())
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 18, height: 18)
                                    .background(Circle().fill(colore(chi)))
                                Text(verbatim: chi.nomeMostrato).font(.system(size: 12.5, weight: .semibold))
                                Text(verbatim: "\(Int(((quote[chi] ?? 0) * 100).rounded()))%")
                                    .font(.system(size: 11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(scelta ? Color.carta.opacity(0.75) : Color.grigio)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Mostra solo le sue battute".loc)
                        if numero(di: chi) != nil, trascrizione != nil {
                            Button { nomeNuovo = chi.hasPrefix("Persona ") ? "" : chi; daRinominare = chi } label: {
                                Image(systemName: "pencil").font(.system(size: 10.5, weight: .bold)).frame(width: 16, height: 16).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(scelta ? Color.carta.opacity(0.75) : Color.grigio)
                            .help("Dai un nome a questa persona".loc)
                            .popover(isPresented: Binding(get: { daRinominare == chi }, set: { if !$0 { daRinominare = nil } }), arrowEdge: .bottom) {
                                rinomina(chi)
                            }
                        }
                    }
                    .foregroundStyle(scelta ? Color.carta : Color.inchiostro)
                    .padding(.leading, 4)
                    .padding(.trailing, 9)
                    .frame(height: 26)
                    .background(Capsule().fill(scelta ? Color.inchiostro : .white))
                    .overlay(Capsule().strokeBorder(Color.inchiostro.opacity(scelta ? 0 : 0.1)))
                }
            }
            .padding(.vertical, 1)
        }
        .scrollIndicators(.never)
    }

    private func rinomina(_ chi: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chi è %@?".loc(chi.nomeMostrato)).font(.system(size: 13, weight: .bold))
            TextField("Nome".loc, text: $nomeNuovo)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .onSubmit { conferma(chi) }
            HStack {
                Text("Vale per tutte le sue battute.").font(.system(size: 11.5)).foregroundStyle(Color.grigio)
                Spacer()
                Button("Salva") { conferma(chi) }
                    .buttonStyle(PulsantePieno(basso: true))
                    .disabled(nomeNuovo.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .foregroundStyle(Color.inchiostro)
        .environment(\.colorScheme, .light)
    }

    private func conferma(_ chi: String) {
        let nome = nomeNuovo.trimmingCharacters(in: .whitespaces)
        guard !nome.isEmpty, let numero = numero(di: chi), let trascrizione else { return }
        daRinominare = nil
        if soloDi == chi { soloDi = nil }
        Task {
            await trascrizione.rinominaPersona(riunione.id, numero: numero, nome: nome)
            leggiTesto()
        }
    }

    /// Il numero della persona dietro un'etichetta: «Persona 2» e' la 2, un nome gia' dato si cerca tra quelli salvati.
    private func numero(di chi: String) -> Int? {
        if chi.hasPrefix("Persona "), let n = Int(chi.dropFirst("Persona ".count)) { return n }
        return riunione.persone?.first { $0.value == chi }.flatMap { Int($0.key) }
    }

    // MARK: voci riconosciute

    /// «Persona 1 sembra Sara», con il si' e il no.
    private func avvisoVoce(_ proposta: PropostaVoce) -> some View {
        // L'etichetta come sta nel file: il nome gia' dato, altrimenti «Persona N». E' il verso opposto di `numero(di:)`.
        let chi = riunione.persone?[String(proposta.numero)] ?? "Persona \(proposta.numero)"
        return HStack(spacing: 8) {
            Image(systemName: "person.wave.2").foregroundStyle(Color.grigio)
            Text("%@ sembra %@".loc(chi.nomeMostrato, proposta.nome))
                .foregroundStyle(Color.grigio)
            Spacer()
            Group {
                Button("Sì, è %@".loc(proposta.nome)) {
                    guard let trascrizione else { return }
                    // Con il nome nuovo il filtro sulla vecchia etichetta non troverebbe piu' niente.
                    if soloDi == chi { soloDi = nil }
                    Task {
                        await trascrizione.confermaVoce(riunione.id, numero: proposta.numero, nome: proposta.nome)
                        togli(proposta)
                    }
                }
                .buttonStyle(PulsanteCapsula())
                Button("Non è %@".loc(proposta.nome)) {
                    guard let trascrizione else { return }
                    Task {
                        await trascrizione.rifiutaVoce(riunione.id, numero: proposta.numero, nome: proposta.nome)
                        togli(proposta)
                    }
                }
                .buttonStyle(PulsanteCapsula(pieno: false))
            }
            // Gli stili a capsula non si sbiadiscono da soli quando il pulsante e' spento.
            .disabled(inModifica != nil)
            .opacity(inModifica == nil ? 1 : 0.5)
        }
        .font(.system(size: 12.5))
    }

    private func togli(_ proposta: PropostaVoce) {
        withAnimation(.easeOut(duration: 0.2)) { proposte.removeAll { $0.id == proposta.id } }
    }

    @ViewBuilder private func rigaTesto(_ riga: TestoRiunione.Riga) -> some View {
        let attiva = riga.id == corrente
        if riga.chi != nil, inModifica == riga.id {
            modifica(riga)
        } else if let chi = riga.chi {
            ConMatita(sempre: correggiSubito && riga.id == 0, cita: { cita(riga) },
                      audio: riproduttore.sorgente == nil ? nil : { salvaAudio(riga) },
                      correggi: trascrizione == nil ? nil : { correggi(riga) }) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Button { riproduttore.ascolta(da: riga.tempo) } label: {
                    Text(Self.orologio(riga.tempo)).font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(attiva ? Color.vermiglio : Color.grigio.opacity(0.8))
                        .frame(width: 50, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!riproduttore.disponibile)
                .help("Ascolta da qui".loc)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: chi.nomeMostrato).font(.system(size: 12.5, weight: .bold)).foregroundStyle(colore(chi))
                    Text(evidenziato(riga.testo, parola: attiva ? passo?.parola : nil))
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                if attiva {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white)
                        .shadow(color: Color.inchiostro.opacity(0.08), radius: 10, y: 4)
                }
            }
            }
        } else {
            HStack(spacing: 10) {
                Rectangle().fill(Color.filo).frame(height: 1)
                Text(verbatim: "\(Self.orologio(riga.tempo))  \(riga.testo)")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.grigio)
                    .fixedSize()
                Rectangle().fill(Color.filo).frame(height: 1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: citazione

    /// La frase con chi l'ha detta, il minuto e la riunione: pronta da incollare.
    private func cita(_ riga: TestoRiunione.Riga) {
        guard let chi = riga.chi else { return }
        let frase = riga.testo.split(whereSeparator: \.isNewline).joined(separator: " ")
        let giorno = riunione.inizio.formatted(.dateTime.day().month(.wide).year())
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("«\(frase)»\n— \(chi.nomeMostrato), \(Self.orologio(riga.tempo)) · \(riunione.titolo), \(giorno)", forType: .string)
    }

    /// Salva in un file l'audio della battuta: chi riceve la citazione puo' sentirla.
    private func salvaAudio(_ riga: TestoRiunione.Riga) {
        guard let sorgente = riproduttore.sorgente, let chi = riga.chi else { return }
        let inizio = tempi[riga.id]?.tempi.first ?? riga.tempo
        let fine = tratti.first { $0.riga.id == riga.id }?.fine ?? riga.tempo + 5
        let pannello = NSSavePanel()
        pannello.allowedContentTypes = [.mpeg4Audio]
        pannello.nameFieldStringValue = "\(riunione.titolo) \(Self.orologio(riga.tempo)) \(chi.nomeMostrato).m4a"
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        pannello.prompt = "Salva".loc
        guard pannello.runModal() == .OK, let uscita = pannello.url else { return }
        Task {
            do {
                try await SpezzoneRiunione.scrivi(da: sorgente, inizio: inizio, fine: fine, in: uscita)
                NSWorkspace.shared.activateFileViewerSelecting([uscita])
            } catch {
                audioNonSalvato = true
            }
        }
    }

    // MARK: correzione

    private func correggi(_ riga: TestoRiunione.Riga) {
        guard let chi = riga.chi else { return }
        bozza = riga.testo.split(whereSeparator: \.isNewline).joined(separator: " ")
        bozzaChi = chi
        inModifica = riga.id
        scrive = true
    }

    /// La prossima «Persona N» libera: per una voce che il riconoscimento ha unito a un'altra.
    private var personaNuova: String {
        let usati = testo.persone.compactMap { $0.hasPrefix("Persona ") ? Int($0.dropFirst(8)) : nil } + (riunione.persone ?? [:]).keys.compactMap { Int($0) }
        return "Persona \((usati.max() ?? 0) + 1)"
    }

    /// La battuta aperta: si riscrive il testo e si sceglie chi l'ha detta. Il minuto non cambia.
    private func modifica(_ riga: TestoRiunione.Riga) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(Self.orologio(riga.tempo)).font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                .foregroundStyle(Color.vermiglio)
                .frame(width: 50, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                Menu {
                    ForEach(testo.persone, id: \.self) { chi in Button(chi.nomeMostrato) { bozzaChi = chi } }
                    if !testo.persone.contains(bozzaChi) { Button(bozzaChi.nomeMostrato) {} }
                    Divider()
                    Button("Nuova persona") { bozzaChi = personaNuova }
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: bozzaChi.nomeMostrato).font(.system(size: 12.5, weight: .bold))
                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundStyle(colore(bozzaChi))
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Capsule().fill(colore(bozzaChi).opacity(0.1)))
                    .contentShape(Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Chi parla".loc)
                TextField("", text: $bozza, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .focused($scrive)
                    .onSubmit { salva(riga) }
                HStack(spacing: 14) {
                    Text("Invio salva, Esc annulla.").font(.system(size: 11.5)).foregroundStyle(Color.grigio)
                    Spacer()
                    Button("Annulla") { inModifica = nil }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.grigio)
                    Button("Salva") { salva(riga) }
                        .buttonStyle(PulsantePieno(basso: true))
                        .disabled(bozza.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white)
            .shadow(color: Color.inchiostro.opacity(0.1), radius: 12, y: 5))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.vermiglio.opacity(0.55), lineWidth: 1.5))
        .padding(.vertical, 4)
        .onExitCommand { inModifica = nil }
    }

    private func salva(_ riga: TestoRiunione.Riga) {
        let nuovo = bozza.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trascrizione, let chi = riga.chi, !nuovo.isEmpty else { return }
        inModifica = nil
        guard nuovo != riga.testo || bozzaChi != chi else { return }
        let nome = bozzaChi
        if soloDi == chi, nome != chi { soloDi = nil }
        Task {
            await trascrizione.correggi(riunione.id, riga: riga.id, testo: nuovo, chi: nome)
            leggiTesto()
            // Le parole della battuta sono cambiate: i tempi salvati si rimettono in fila sul testo nuovo.
            allinea(testo.righe.compactMap { tempi[$0.id] })
        }
    }

    /// Il testo con le parole cercate in evidenza. Con `parola`: quella che si sta ascoltando ha il fondo, quelle dopo sono piu' chiare.
    private func evidenziato(_ testo: String, parola: Int? = nil) -> AttributedString {
        var uscita = AttributedString(testo)
        if let parola {
            var n = 0, da = uscita.startIndex
            while n < parola, let spazio = uscita[da...].range(of: " ") { da = spazio.upperBound; n += 1 }
            if n == parola {
                let a = uscita[da...].range(of: " ")?.lowerBound ?? uscita.endIndex
                if da < a { uscita[da..<a].backgroundColor = Color.vermiglio.opacity(0.22) }
                if a < uscita.endIndex { uscita[a...].foregroundColor = Color.grigio.opacity(0.7) }
            }
        }
        let cerca = ricerca.trimmingCharacters(in: .whitespaces)
        guard !cerca.isEmpty else { return uscita }
        var da = uscita.startIndex
        while let trovato = uscita[da...].range(of: cerca, options: [.caseInsensitive, .diacriticInsensitive]) {
            uscita[trovato].backgroundColor = Color.vermiglio.opacity(0.25)
            da = trovato.upperBound
        }
        return uscita
    }

    private static let richiesta = "Questa è la trascrizione di una riunione, con i minuti e chi parla. Fammi un riassunto in tre parti: decisioni prese, cose da fare (con chi le deve fare) e punti rimasti aperti. Usa solo quello che c'è nel testo: se una cosa non è stata detta, non scriverla."

    private func leggiTesto() {
        if let file, let contenuto = try? String(contentsOf: file, encoding: .utf8) {
            grezzo = contenuto
            testo = TestoRiunione.leggi(contenuto)
        }
        caricato = true
    }

    /// `mm:ss`, con i minuti che superano 59: come nel file.
    private static func orologio(_ secondi: TimeInterval) -> String {
        let totale = max(0, Int(secondi.rounded(.down)))
        return String(format: "%02d:%02d", totale / 60, totale % 60)
    }
}

/// Una battuta con i suoi comandi, che compaiono passandoci sopra: cita, salva l'audio, correggi.
private struct ConMatita<Contenuto: View>: View {
    /// Solo per le anteprime: i comandi si vedono senza il puntatore.
    var sempre = false
    let cita: () -> Void
    /// Nil se l'audio non c'e' o si sta ancora preparando.
    let audio: (() -> Void)?
    /// Nil se il testo non si puo' correggere.
    let correggi: (() -> Void)?
    @ViewBuilder let contenuto: Contenuto
    @State private var sopra = false
    @State private var copiata = false

    var body: some View {
        contenuto
            .overlay(alignment: .topTrailing) {
                if sopra || sempre {
                    HStack(spacing: 5) {
                        comando(copiata ? "checkmark" : "quote.opening", copiata ? "Copiata" : "Copia la citazione", azione: copia)
                        if let audio { comando("waveform", "Salva l'audio di questa battuta", azione: audio) }
                        if let correggi { comando("pencil", "Correggi questa battuta", azione: correggi) }
                    }
                    .padding(.top, 5)
                    .padding(.trailing, 8)
                }
            }
            .contentShape(Rectangle())
            .onHover { sopra = $0 }
            .contextMenu {
                Button("Copia la citazione", action: cita)
                if let audio { Button("Salva l'audio di questa battuta…", action: audio) }
                if let correggi { Button("Correggi questa battuta", action: correggi) }
            }
    }

    private func copia() {
        cita()
        copiata = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copiata = false
        }
    }

    private func comando(_ simbolo: String, _ nome: String, azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Image(systemName: simbolo)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(Color.inchiostro)
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white))
                .overlay(Circle().strokeBorder(Color.inchiostro.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(nome.loc)
        .accessibilityLabel(nome.loc)
    }
}

/// Campo di ricerca piccolo, bianco con il bordo.
private struct CampoCerca: View {
    @Binding var testo: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.grigio)
            TextField("Cerca nel testo".loc, text: $testo).textFieldStyle(.plain)
            if !testo.isEmpty {
                Button { testo = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancella la ricerca")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.inchiostro.opacity(0.12)))
    }
}

extension String {
    /// Il nome di chi parla come si mostra: nei file resta «Tu» e «Persona N», sullo schermo segue la lingua dell'app.
    var nomeMostrato: String {
        if self == "Tu" { return "Tu".loc }
        if hasPrefix("Persona "), let n = Int(dropFirst(8)) { return "Persona %d".loc(n) }
        return self
    }
}

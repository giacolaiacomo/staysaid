import AppKit
import AVFoundation
import EventKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import VoceCore

/// Classic window: sidebar with the logo, the section on a paper background to the right.
struct FinestraVoce: View {
    let ambiente: Ambiente

    private enum Sezione: Hashable, CaseIterable, Identifiable {
        case dettature, riunioni, dizionario, impostazioni
        var id: Self { self }
        var nome: String {
            switch self {
            case .dettature: "Dettature"
            case .riunioni: "Riunioni"
            case .dizionario: "Dizionario"
            case .impostazioni: "Impostazioni"
            }
        }
        var icona: String {
            switch self {
            case .dettature: "text.bubble"
            case .riunioni: "person.2"
            case .dizionario: "character.book.closed"
            case .impostazioni: "gearshape"
            }
        }
    }

    @State private var sezione: Sezione
    /// Previews only: the Meetings section opens on the most recent meeting.
    private let apriRiunione: Bool
    private let correggiBattuta: Bool
    private let apriAvanzate: Bool
    private let apriVoci: Bool
    /// Previews only: text already typed in the meeting search.
    private let cercaRiunioni: String
    private let apriRevisione: Bool
    private let apriParola: String?
    /// Previews only: the Dictionary section opens on the quick texts.
    private let apriRapidi: Bool
    /// Settings opens on the Help tab.
    @State private var aiuto: Bool
    /// Settings opens on the Recap tab.
    @State private var schedaRecap: Bool
    /// `apri` is for previews: the name of the section to show.
    init(ambiente: Ambiente, apri: String? = nil) {
        self.ambiente = ambiente
        let scelta: Sezione = switch apri {
        case "riunioni", "lettore", "recap", "correggi", "revisione": .riunioni
        case "dizionario", "parola", "rapidi": .dizionario
        case "cerca": .riunioni
        case "impostazioni", "aiuto", "avanzate", "voci", "impostazioni-recap": .impostazioni
        default: .dettature
        }
        _sezione = State(initialValue: scelta)
        apriRiunione = apri == "lettore" || apri == "recap" || apri == "correggi"
        correggiBattuta = apri == "correggi"
        cercaRiunioni = apri == "cerca" ? "schedule" : ""
        apriParola = apri == "parola" ? "Kubernetes" : nil
        apriRapidi = apri == "rapidi"
        _aiuto = State(initialValue: apri == "aiuto")
        _schedaRecap = State(initialValue: apri == "impostazioni-recap")
        apriAvanzate = apri == "avanzate"
        apriVoci = apri == "voci"
        apriRevisione = apri == "revisione"
    }

    // In pieces on purpose: as one chain the compiler gives up on its types.
    var body: some View {
        radice
            // The meeting reader finds it here; nil without meetings.
            .environment(ambiente.porteRecap)
            .onAppear { collegaRecap() }
            .onReceive(NotificationCenter.default.publisher(for: .apriSezione)) { nota in apriSezione(nota) }
            .background { scorciatoie }
    }

    private var radice: some View {
        Group {
            if ambiente.preparazione.aperta {
                Benvenuto(preparazione: ambiente.preparazione)
            } else {
                contenuto
            }
        }
        .foregroundStyle(Color.inchiostro)
        .environment(\.colorScheme, .light)
        .tint(.vermiglio)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(edges: .top)
    }

    /// Command+1…4 switches section, Command+comma opens Settings.
    private var scorciatoie: some View {
        Group {
            ForEach(Array(Sezione.allCases.enumerated()), id: \.offset) { n, s in
                Button("") { sezione = s }.keyboardShortcut(KeyEquivalent(Character("\(n + 1)")), modifiers: .command)
            }
            Button("") { sezione = .impostazioni }.keyboardShortcut(",", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// The recap of a meeting can bring the window to Settings › Recap.
    private func collegaRecap() {
        ambiente.porteRecap?.apriImpostazioni = {
            schedaRecap = true
            sezione = .impostazioni
        }
    }

    private func apriSezione(_ nota: Notification) {
        guard let nome = nota.object as? String else { return }
        aiuto = nome == "aiuto"
        let richiesta: Sezione? = nome == "aiuto" ? .impostazioni : Sezione.allCases.first { "\($0)" == nome }
        if let richiesta { sezione = richiesta }
    }

    private var contenuto: some View {
        HStack(spacing: 0) {
            binario
            switch sezione {
            case .dettature: VistaDettature(coordinatore: ambiente.coordinatore)
            case .riunioni: VistaRiunioni(riunioni: ambiente.riunioni, trascrizione: ambiente.trascrizione, apriPrima: apriRiunione, cerca: cercaRiunioni, correggi: correggiBattuta, revisione: apriRevisione)
            case .dizionario: VistaDizionario(archivio: ambiente.archivio, apriParola: apriParola, testiRapidi: apriRapidi)
            case .impostazioni: Impostazioni(preparazione: ambiente.preparazione, preparazioneVoci: ambiente.preparazioneVoci, trascrizione: ambiente.trascrizione, scarichiRecap: ambiente.porteRecap == nil ? nil : ambiente.scarichiRecap, aiuto: $aiuto, schedaRecap: $schedaRecap, avanzateSubito: apriAvanzate, vociSubito: apriVoci) { ambiente.applicaScelte() }
            }
        }
        .background(Color.carta)
    }

    /// Dark rail on the left: the mark, the sections as icons, settings at the bottom.
    private var binario: some View {
        VStack(spacing: 8) {
            LogoVoce().fill(Color.brace).frame(width: 20, height: 27).padding(.bottom, 14)
            ForEach(Array([Sezione.dettature, .riunioni, .dizionario].enumerated()), id: \.offset) { n, s in voce(s, numero: n + 1) }
            Spacer()
            voce(.impostazioni, numero: nil)
        }
        .padding(.top, 54)
        .padding(.bottom, 14)
        .frame(width: 76)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.inchiostro)
    }

    private func voce(_ s: Sezione, numero: Int?) -> some View {
        let scelta = sezione == s
        return Button {
            sezione = s
        } label: {
            Image(systemName: s.icona)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(scelta ? Color.white : Color.carta.opacity(0.6))
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(scelta ? Color.brace : .clear))
                .shadow(color: scelta ? Color.brace.opacity(0.35) : .clear, radius: 7, y: 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(s.nome.loc)  \(numero.map { "⌘\($0)" } ?? "⌘,")")
        .accessibilityLabel(s.nome.loc)
        .accessibilityAddTraits(scelta ? .isSelected : [])
    }
}

/// The middle column, the same in every section: the title and, below, what drives the content on the right.
struct Colonna<Contenuto: View>: View {
    let titolo: String
    @ViewBuilder let contenuto: Contenuto

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(titolo.loc).font(Caratteri.titolo(24, peso: 750)).tracking(-0.4)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                contenuto
            }
            .padding(.top, 30)
            .frame(width: 272, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color.sabbiaChiara)
            Rectangle().fill(Color.inchiostro.opacity(0.1)).frame(width: 1)
        }
    }
}

/// Small heading for a group inside the column.
struct TitolettoColonna: View {
    let testo: String

    var body: some View {
        Text(testo.loc).font(.system(size: 10.5, weight: .bold)).tracking(0.7).textCase(.uppercase)
            .foregroundStyle(Color.grigio.opacity(0.85))
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 6)
    }
}

/// A selectable column row: name on the left, a number or value on the right.
struct RigaColonna: View {
    let nome: String
    var valore: String? = nil
    var simbolo: String? = nil
    var scelta = false
    /// A status dot instead of the symbol: green if it works, red if missing.
    var pallino: Bool? = nil
    var azione: (() -> Void)? = nil

    var body: some View {
        let riga = HStack(spacing: 9) {
            if let pallino {
                Circle().fill(pallino ? Color(.sRGB, red: 0.31, green: 0.61, blue: 0.43) : Color.vermiglio).frame(width: 7, height: 7).frame(width: 16)
            } else if let simbolo {
                Image(systemName: simbolo).font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(scelta ? Color.vermiglio : Color.grigio).frame(width: 16)
            }
            Text(nome).font(.system(size: 13, weight: scelta ? .semibold : .regular)).lineLimit(1)
            Spacer(minLength: 6)
            if let valore { Text(valore).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.grigio).lineLimit(1) }
        }
        .padding(.leading, 13)
        .padding(.trailing, 16)
        .frame(height: 30)
        .background(scelta ? Color.carta : .clear)
        .overlay(alignment: .leading) { Rectangle().fill(scelta ? Color.vermiglio : .clear).frame(width: 3) }
        .contentShape(Rectangle())
        if let azione {
            Button(action: azione) { riga }.buttonStyle(.plain).accessibilityAddTraits(scelta ? .isSelected : [])
        } else {
            riga
        }
    }
}

/// Dictations: status and key gestures on the left, history on the right.
private struct VistaDettature: View {
    let coordinatore: Coordinatore
    @State private var ricerca = ""

    private var stato: (testo: String, acceso: Bool) {
        switch coordinatore.stato {
        case .ferma: ("Pronta", false)
        case .registra: ("Ti ascolto", true)
        case .trascrive: ("Trascrivo…", true)
        case .errore: ("Qualcosa non va", true)
        }
    }

    /// Dictations, words and minutes saved from `inizio` to today. Typing runs at about 40 words per minute.
    private func numeri(da inizio: Date) -> (dettature: Int, parole: Int, risparmiati: Int) {
        let voci = coordinatore.ultime.filter { $0.data >= inizio }
        let parole = voci.reduce(0) { $0 + ($1.testo ?? "").split(separator: " ").count }
        let minuti = Double(parole) / 40 - voci.reduce(0) { $0 + $1.durata } / 60
        return (voci.count, parole, max(0, Int(minuti.rounded())))
    }

    /// A number with its label below, always on one line: the unit sits next to the number.
    private func numero(_ valore: Int, _ nome: String, unita: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: valore.formatted()).font(Caratteri.titolo(19, peso: 750)).monospacedDigit()
                if let unita { Text(unita.loc).font(.system(size: 12, weight: .semibold)) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            Text(nome.loc).font(.system(size: 11)).foregroundStyle(Color.grigio).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        HStack(spacing: 0) {
            Colonna(titolo: "Dettature") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Circle().fill(stato.acceso ? Color.brace : Color.carta.opacity(0.4)).frame(width: 8, height: 8)
                        Text(stato.testo.loc).font(.system(size: 13.5, weight: .bold))
                        Spacer()
                        Tasto(nome: Scelte.tasto.nome, scuro: true, piccolo: true)
                    }
                    // The three lines of the voice: still when ready, alive while listening.
                    TimelineView(.animation(paused: !stato.acceso)) { orologio in
                        SegnoVivo(forma: 0, traccia: 1, centro: CGPoint(x: 104, y: 17), larghezza: 13,
                                  battito: stato.acceso ? orologio.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600) : 1.3,
                                  ampiezza: 0.34)
                            .fill(Color.brace)
                    }
                    .frame(height: 34)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .accessibilityHidden(true)
                }
                .foregroundStyle(Color.carta)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.inchiostro))
                .shadow(color: Color.inchiostro.opacity(0.2), radius: 10, y: 5)
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        let oggi = numeri(da: Calendar.current.startOfDay(for: Date()))
                        let settimana = numeri(da: Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date())) ?? Date())
                        TitolettoColonna(testo: "Oggi")
                        HStack(spacing: 8) {
                            numero(oggi.dettature, "dettature")
                            numero(oggi.parole, "parole")
                            numero(oggi.risparmiati, "risparmiati", unita: "min")
                        }
                        .padding(.horizontal, 16)
                        Text("Negli ultimi 7 giorni: %d parole, circa %d min risparmiati rispetto a scriverle.".loc(settimana.parole, settimana.risparmiati))
                            .font(.system(size: 11.5)).foregroundStyle(Color.grigio).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16).padding(.top, 8)

                        TitolettoColonna(testo: "In uso")
                        RigaColonna(nome: "Microfono".loc, valore: Microfoni.elenco().first { $0.id == Scelte.microfono }?.nome ?? "Quello di sistema".loc, simbolo: "mic") {
                            NotificationCenter.default.post(name: .apriSezione, object: "impostazioni")
                        }
                        RigaColonna(nome: "Lingua".loc, valore: Scelte.codiceLingua == "auto" ? "Automatica".loc : (Scelte.lingue.first { $0.codice == Scelte.codiceLingua }?.nome ?? Scelte.codiceLingua), simbolo: "globe") {
                            NotificationCenter.default.post(name: .apriSezione, object: "impostazioni")
                        }

                        TitolettoColonna(testo: "Come si usa")
                        VStack(alignment: .leading, spacing: 11) {
                            gesto("hand.tap", "Un tocco", "Inizia. Un altro tocco finisce e scrive.")
                            gesto("hand.point.down", "Tieni premuto", "Detti finché lo tieni giù.")
                            gesto("return", "Due tocchi alla fine", "Scrive senza premere Invio.")
                            gesto("arrow.uturn.backward", "Maiuscole e un tocco", "Riscrive l'ultima dettatura dove hai il cursore.")
                            gesto("escape", "Esc", "Annulla la dettatura.")
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 2)
                        .padding(.bottom, 16)
                    }
                }
                .scrollIndicators(.never)
            }
            VStack(spacing: 10) {
                HStack {
                    Text("Oggi e i giorni scorsi").font(.system(size: 13)).foregroundStyle(Color.grigio)
                    Spacer()
                    CampoRicerca(testo: $ricerca, invito: "Cerca nelle dettature").frame(width: 240)
                }
                .padding(.horizontal, 24)
                Cronologia(coordinatore: coordinatore, ricerca: ricerca)
            }
            .padding(.top, 30)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func gesto(_ simbolo: String, _ nome: String, _ cosa: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: simbolo)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.vermiglio)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white))
            VStack(alignment: .leading, spacing: 1) {
                Text(nome.loc).font(.system(size: 12.5, weight: .semibold))
                Text(cosa.loc).font(.system(size: 11.5)).foregroundStyle(Color.grigio).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: style

extension View {
    /// Scrolling content fades toward the edges instead of being cut off.
    func sfumaBordi() -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 10)
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 32)
            }
        }
    }

    /// White card with soft corners and a light shadow.
    func scheda(margine: CGFloat = 14) -> some View {
        padding(margine)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
            .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
            .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
    }
}

/// Filled button, vermilion unless stated otherwise.
struct PulsantePieno: ButtonStyle {
    var colore: Color = .vermiglio
    var largo = false
    /// Shorter and narrower, for secondary commands.
    var basso = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: basso ? 12.5 : 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, basso ? 12 : 20)
            .frame(maxWidth: largo ? .infinity : nil)
            .frame(height: basso ? 28 : 38)
            .background(Capsule()
                .fill(colore.opacity(configuration.isPressed ? 0.8 : 1)))
            .contentShape(Capsule())
    }
}

/// Small status label.
struct Chip: View {
    let testo: String
    var colore: Color? = nil

    var body: some View {
        Text(testo.loc)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(colore ?? Color.inchiostro.opacity(0.75))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill((colore ?? Color.inchiostro).opacity(colore == nil ? 0.06 : 0.12)))
    }
}

/// Borderless action icon, grey.
struct Azione: View {
    let simbolo: String
    let nome: String
    /// True for actions with no visible effect (copy): after the click the icon briefly turns into a checkmark.
    var conferma = false
    let azione: () -> Void
    @State private var fatta = false

    var body: some View {
        Button {
            azione()
            guard conferma else { return }
            fatta = true
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                fatta = false
            }
        } label: {
            Image(systemName: fatta ? "checkmark" : simbolo)
                .font(.system(size: 13, weight: fatta ? .bold : .medium))
                .foregroundStyle(fatta ? AnyShapeStyle(Color.vermiglio) : AnyShapeStyle(.secondary))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(nome.loc)
        .accessibilityLabel(nome.loc)
    }
}

/// White pill search field.
struct CampoRicerca: View {
    @Binding var testo: String
    let invito: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(invito.loc, text: $testo).textFieldStyle(.plain)
            if !testo.isEmpty {
                Button { testo = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancella la ricerca")
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.inchiostro.opacity(0.12)))
    }
}

/// Empty list.
struct Vuoto: View {
    let titolo: String
    let simbolo: String
    let descrizione: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: simbolo)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.vermiglio)
                .frame(width: 56, height: 56)
                .background(Circle().fill(Color.vermiglio.opacity(0.1)))
                .padding(.bottom, 6)
            Text(titolo.loc).font(Caratteri.titolo(20))
            Text(descrizione.loc).font(.system(size: 13.5)).foregroundStyle(Color.grigio).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// «Today 18:42», «Yesterday 17:03», «15 Dec 10:15».
private func quando(_ data: Date) -> String {
    let ora = data.formatted(.dateTime.hour().minute())
    let calendario = Calendar.current
    if calendario.isDateInToday(data) { return "Oggi %@".loc(ora) }
    if calendario.isDateInYesterday(data) { return "Ieri %@".loc(ora) }
    return "\(data.formatted(.dateTime.day().month(.abbreviated))) \(ora)"
}

// MARK: dictations

private struct Cronologia: View {
    let coordinatore: Coordinatore
    let ricerca: String

    private var filtrate: [Dettatura] {
        let r = ricerca.trimmingCharacters(in: .whitespaces)
        guard !r.isEmpty else { return coordinatore.ultime }
        return coordinatore.ultime.filter { ($0.testo ?? "").localizedCaseInsensitiveContains(r) }
    }

    /// Dictations grouped by day, newest first.
    private var giorni: [(giorno: Date, voci: [Dettatura])] {
        let calendario = Calendar.current
        let gruppi = Dictionary(grouping: filtrate) { calendario.startOfDay(for: $0.data) }
        return gruppi.keys.sorted(by: >).map { ($0, gruppi[$0] ?? []) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if filtrate.isEmpty {
                if ricerca.isEmpty {
                    Vuoto(titolo: "Nessuna dettatura", simbolo: "waveform", descrizione: "Premi %@ per dettare.".loc(Scelte.tasto.nome))
                } else {
                    Vuoto(titolo: "Nessun risultato", simbolo: "magnifyingglass",
                          descrizione: "Nessuna dettatura contiene «%@».".loc(ricerca))
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(giorni, id: \.giorno) { gruppo in
                            HStack(alignment: .firstTextBaseline) {
                                Text(nome(gruppo.giorno)).font(.system(size: 13, weight: .semibold))
                                Spacer()
                                Text(riassunto(gruppo.voci)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.grigio)
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, 8)
                            VStack(spacing: 0) {
                                ForEach(gruppo.voci) { d in
                                    RigaDettatura(dettatura: d, coordinatore: coordinatore)
                                    if d.id != gruppo.voci.last?.id {
                                        Rectangle().fill(Color.filo).frame(height: 1).padding(.leading, 78)
                                    }
                                }
                            }
                            .scheda(margine: 0)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 28)
                }
                .scrollIndicators(.never)
                .sfumaBordi()
            }
        }
        .task { await coordinatore.ricarica() }
    }

    private func nome(_ giorno: Date) -> String {
        let calendario = Calendar.current
        if calendario.isDateInToday(giorno) { return "Oggi".loc }
        if calendario.isDateInYesterday(giorno) { return "Ieri".loc }
        let testo = giorno.formatted(.dateTime.weekday(.wide).day().month(.wide))
        return testo.prefix(1).uppercased() + testo.dropFirst()
    }

    /// «4 dictations · 1:06 of voice».
    private func riassunto(_ voci: [Dettatura]) -> String {
        let durata = Duration.seconds(voci.reduce(0) { $0 + $1.durata }).formatted(.time(pattern: .minuteSecond))
        return voci.count == 1 ? "1 dettatura · %@ di voce".loc(durata) : "%d dettature · %@ di voce".loc(voci.count, durata)
    }
}

private struct RigaDettatura: View {
    let dettatura: Dettatura
    let coordinatore: Coordinatore
    @State private var sopra = false

    private var audioPresente: Bool {
        guard let audio = dettatura.audio else { return false }
        return FileManager.default.fileExists(atPath: audio)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(dettatura.data.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 13, weight: .semibold))
                Text(Duration.seconds(dettatura.durata).formatted(.time(pattern: .minuteSecond)))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.grigio)
            }
            .monospacedDigit()
            .frame(width: 62, alignment: .leading)

            if let testo = dettatura.testo {
                Text(testo)
                    .font(.system(size: 14))
                    .lineSpacing(2.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // No text and no error while the engine works: it is being transcribed, not failed.
                let inLavoro = dettatura.errore == nil && coordinatore.stato == .trascrive
                Text((inLavoro ? "Trascrivo…" : dettatura.errore ?? "Non trascritta").loc)
                    .font(.system(size: 14))
                    .foregroundStyle(inLavoro ? Color.grigio : Color.vermiglio)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 0) {
                if let testo = dettatura.testo {
                    Azione(simbolo: "doc.on.doc", nome: "Copia", conferma: true) { Coordinatore.copiaNegliAppunti(testo) }
                }
                if audioPresente {
                    Azione(simbolo: "arrow.clockwise", nome: "Trascrivi di nuovo e copia", conferma: true) { coordinatore.riprova(dettatura.id) }
                }
                Azione(simbolo: "trash", nome: "Elimina") { Task { await coordinatore.elimina(dettatura.id) } }
            }
            .opacity(sopra ? 1 : 0.4)
            .padding(.leading, 10)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(sopra ? Color.inchiostro.opacity(0.025) : .clear)
        .onHover { sopra = $0 }
    }
}

// MARK: meetings

/// Running bar while transcribing: transcription does not know how far along it is.
struct BarraLavoro: View {
    @State private var posizione: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            Capsule().fill(Color.inchiostro.opacity(0.07))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.vermiglio)
                        .frame(width: g.size.width * 0.35)
                        .offset(x: posizione * g.size.width * 0.65)
                }
                .clipShape(Capsule())
        }
        .frame(height: 5)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { posizione = 1 }
        }
        .accessibilityLabel("Trascrizione in corso")
    }
}

// MARK: dictionary

// MARK: settings

/// Settings group: bold title and rows in a white card.
struct Gruppo<Contenuto: View>: View {
    let titolo: String
    @ViewBuilder let contenuto: Contenuto

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(titolo.loc).font(.system(size: 14, weight: .bold)).padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 13) { contenuto }
                .font(.system(size: 14.5))
                .scheda(margine: 18)
        }
        .padding(.top, 6)
    }
}

/// Row with the name on the left and status or controls on the right.
struct Riga<Destra: View>: View {
    let nome: String
    @ViewBuilder let destra: Destra

    var body: some View {
        HStack(spacing: 8) {
            Text(nome.loc)
            Spacer(minLength: 8)
            destra
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .frame(minHeight: 26)
    }
}

/// Small grey note under a row.
struct Nota: View {
    let testo: String
    var colore: Color = .grigio

    var body: some View {
        Text(testo.loc)
            .font(.system(size: 13))
            .lineSpacing(2)
            .foregroundStyle(colore)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Impostazioni: View {
    let preparazione: Preparazione
    /// The download of the speaker model.
    let preparazioneVoci: Preparazione
    /// Nil without meetings.
    let trascrizione: TrascrizioneRiunioni?
    /// The downloads of the recap models; nil without meetings.
    let scarichiRecap: [String: ScaricoRecap]?
    /// Help tab requested from outside: it opens and the request is cleared.
    @Binding var aiuto: Bool
    /// Same for the Meetings tab, requested from the recap of a meeting.
    @Binding var schedaRecap: Bool
    /// Previews only.
    var avanzateSubito = false
    /// Previews only: the Meetings tab, where the voices are.
    var vociSubito = false
    /// Call after every change to a dictation setting.
    let applica: () -> Void
    @State private var linguaDettatura = Scelte.codiceLingua
    @State private var stile = Scelte.stile
    @State private var microfonoScelto = Scelte.microfono ?? ""
    @State private var microfoni = Microfoni.elenco()
    @State private var silenzio = Scelte.secondiSilenzio
    @State private var giorniAudio = Scelte.giorniAudio
    @State private var minutiModello = Scelte.minutiModello
    @State private var suoni = Scelte.suoni
    @State private var musicaInPausa = Scelte.musicaInPausa
    @State private var chiediRiunione = Scelte.chiediRiunione
    @State private var comandiEsterni = Scelte.comandiEsterni
    @State private var programmiSenzaDomanda = ProgrammiSenzaDomanda.lista
    @State private var riconosciVoci = Scelte.riconosciVoci
    @State private var chiedeCancellaVoci = false
    @State private var vociConosciute: [VoceConosciuta] = []
    @State private var tasto = Scelte.tasto
    @State private var lingua = LinguaApp.scelta
    @State private var linguaNuova: LinguaApp?
    @State private var copiatoPer: String?
    /// The MCP server sits next to the executable, inside the app.
    private static let serverAssistenti = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        .deletingLastPathComponent().appendingPathComponent("staysaid-mcp").path
    private func copia(_ testo: String, per chi: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(testo, forType: .string)
        copiatoPer = chi
    }
    @State private var chiedeAzzera = false
    @State private var microfono = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var accessibilita = AXIsProcessTrusted()
    @State private var calendario = CalendarioRiunioni.permesso
    @State private var login = SMAppService.mainApp.status
    @State private var erroreLogin: String?
    @State private var modelloPresente = false
    @State private var parlantiPresente = false
    @State private var cartellaTesti = CartellaTesti.url
    @State private var programmiInvio = ProgrammiInvio.lista
    @State private var audioChiamate: ProvaAudio = UserDefaults.standard.bool(forKey: Self.chiaveAudio) ? .funziona : .daProvare

    private enum ProvaAudio { case daProvare, inCorso, funziona, nonFunziona }
    private static let chiaveAudio = "audioChiamateFunziona"

    private enum Scheda: String, CaseIterable, Identifiable {
        case dettatura = "Dettatura", riunioni = "Riunioni", recap = "Recap", generale = "Generale", avanzate = "Avanzate", aiuto = "Aiuto"
        var id: Self { self }
        var icona: String {
            switch self {
            case .dettatura: "mic"
            case .riunioni: "person.2"
            case .recap: "list.bullet.clipboard"
            case .generale: "slider.horizontal.3"
            case .avanzate: "wrench.and.screwdriver"
            case .aiuto: "ladybug"
            }
        }
        var cosa: String {
            switch self {
            case .dettatura: "Tasto, lingua, microfono"
            case .riunioni: "Registrazione e file"
            case .recap: "Chi lo scrive e cosa contiene"
            case .generale: "Permessi, avvio, lingua"
            case .avanzate: "Modello, assistenti AI, primo avvio"
            case .aiuto: "Segnala un problema o un'idea"
            }
        }
    }

    @State private var scheda: Scheda = .dettatura

    var body: some View {
        HStack(spacing: 0) {
            Colonna(titolo: "Impostazioni") {
                ForEach(Scheda.allCases.filter { $0 != .recap || scarichiRecap != nil }) { s in
                    let scelta = scheda == s
                    Button { scheda = s } label: {
                        HStack(spacing: 11) {
                            Image(systemName: s.icona)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(scelta ? Color.white : Color.vermiglio)
                                .frame(width: 30, height: 30)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(scelta ? Color.vermiglio : .white))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.rawValue.loc).font(.system(size: 13.5, weight: .semibold))
                                Text(s.cosa.loc).font(.system(size: 11.5)).foregroundStyle(Color.grigio).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 13)
                        .padding(.trailing, 12)
                        .padding(.vertical, 9)
                        .background(scelta ? Color.carta : .clear)
                        .overlay(alignment: .leading) { Rectangle().fill(scelta ? Color.vermiglio : .clear).frame(width: 3) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(scelta ? .isSelected : [])
                }
                TitolettoColonna(testo: "Stato")
                RigaColonna(nome: "Microfono".loc, valore: (microfono == .authorized ? "Concesso" : "Manca").loc, pallino: microfono == .authorized) { scheda = .generale }
                RigaColonna(nome: "Accessibilità".loc, valore: (accessibilita ? "Concesso" : "Manca").loc, pallino: accessibilita) { scheda = .generale }
                RigaColonna(nome: "Calendario".loc, valore: (calendario == .fullAccess ? "Concesso" : "Manca").loc, pallino: calendario == .fullAccess) { scheda = .generale }
                RigaColonna(nome: "Modello".loc, valore: (modelloPresente ? "Installato" : "Manca").loc, pallino: modelloPresente) { scheda = .avanzate }
                Spacer()
                HStack(spacing: 6) {
                    Text(verbatim: "Staysaid \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .foregroundStyle(Color.grigio)
                    if Aggiornamenti.disponibili {
                        Spacer(minLength: 4)
                        Button("Cerca aggiornamenti") { Aggiornamenti.controlla() }
                            .buttonStyle(.plain).foregroundStyle(Color.vermiglio).fontWeight(.semibold)
                    }
                }
                .font(.system(size: 11))
                .padding(.horizontal, 16).padding(.vertical, 9)
            }
        ScrollView {
            VStack(spacing: 12) {
                Text(scheda.rawValue.loc).font(Caratteri.titolo(22, peso: 750)).tracking(-0.3)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).padding(.top, 30)
                switch scheda {
                case .dettatura:
                    Gruppo(titolo: "Scorciatoia") {
                        Riga(nome: "Tasto della dettatura") {
                            Picker("Tasto della dettatura", selection: $tasto) {
                                ForEach(TastoDettatura.allCases) { Text(verbatim: $0.nome).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: tasto) { Scelte.tasto = tasto; applica() }
                        }
                        Nota(testo: "Un tocco per iniziare e un altro per finire, oppure tienilo premuto mentre parli. Due tocchi veloci alla fine incollano senza Invio. Esc annulla.")
                    }

                    Gruppo(titolo: "Dettatura") {
                        Riga(nome: "Lingua in cui detti") {
                            Picker("Lingua in cui detti", selection: $linguaDettatura) {
                                Text("Automatica").tag("auto")
                                Divider()
                                ForEach(Scelte.lingue, id: \.codice) { Text(verbatim: $0.nome).tag($0.codice) }
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: linguaDettatura) { Scelte.codiceLingua = linguaDettatura; applica() }
                        }
                        Nota(testo: "Con «Automatica» Staysaid riconosce la lingua da sola. Sulle frasi molto corte può sbagliare: se detti sempre nella stessa lingua, sceglila.")
                        Divider().opacity(0.5)
                        Riga(nome: "Stile") {
                            Picker("Stile", selection: $stile) {
                                Text("Pulito, senza «ehm»").tag(Stile.pulito)
                                Text("Parola per parola").tag(Stile.fedele)
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: stile) { Scelte.stile = stile; applica() }
                        }
                        Divider().opacity(0.5)
                        Riga(nome: "Microfono") {
                            Picker("Microfono", selection: $microfonoScelto) {
                                Text("Quello di sistema").tag("")
                                Divider()
                                ForEach(microfoni) { Text(verbatim: $0.nome).tag($0.id) }
                                // Selected and now disconnected: it stays in the list, so you can see what is set.
                                if !microfonoScelto.isEmpty, !microfoni.contains(where: { $0.id == microfonoScelto }) {
                                    Text("Non collegato").tag(microfonoScelto)
                                }
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: microfonoScelto) { Scelte.microfono = microfonoScelto.isEmpty ? nil : microfonoScelto; applica() }
                        }
                        Nota(testo: "Vale per la dettatura e per le riunioni, dalla prossima registrazione.")
                        Divider().opacity(0.5)
                        Riga(nome: "Ferma da sola dopo un silenzio di") {
                            Picker("Ferma da sola dopo un silenzio di", selection: $silenzio) {
                                Text("30 secondi").tag(30)
                                Text("1 minuto").tag(60)
                                Text("2 minuti").tag(120)
                                Text("5 minuti").tag(300)
                                Text("Mai").tag(0)
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: silenzio) { Scelte.secondiSilenzio = silenzio; applica() }
                        }
                        Divider().opacity(0.5)
                        Riga(nome: "Tieni l'audio delle dettature per") {
                            Picker("Tieni l'audio delle dettature per", selection: $giorniAudio) {
                                Text("1 giorno").tag(1)
                                Text("7 giorni").tag(7)
                                Text("30 giorni").tag(30)
                                Text("Sempre").tag(0)
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: giorniAudio) { Scelte.giorniAudio = giorniAudio }
                        }
                        Nota(testo: "Il testo resta sempre. L'audio serve per trascrivere di nuovo una dettatura.")
                        Divider().opacity(0.5)
                        Toggle(isOn: $suoni) {
                            Text("Suono all'inizio e alla fine").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .onChange(of: suoni) { Scelte.suoni = suoni }
                        Divider().opacity(0.5)
                        Toggle(isOn: $musicaInPausa) {
                            Text("Metti in pausa la musica mentre detti").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .onChange(of: musicaInPausa) { Scelte.musicaInPausa = musicaInPausa }
                        Nota(testo: "Se sul Mac sta suonando qualcosa, Staysaid preme play/pausa quando inizi a dettare e lo ripreme quando finisci. Durante una chiamata non lo fa.")
                    }

                    Gruppo(titolo: "Invio dopo la dettatura") {
                        Nota(testo: "In questi programmi Staysaid incolla il testo e preme Invio, se il cursore è rimasto dov'era quando hai iniziato. Per incollare senza Invio, finisci la dettatura con due tocchi veloci del tasto.")
                        ForEach(programmiInvio, id: \.self) { programma in
                            Divider().opacity(0.5)
                            Riga(nome: ProgrammiInvio.nome(programma)) {
                                Button("Togli") { cambiaProgrammi(programmiInvio.filter { $0 != programma }) }
                            }
                        }
                        Divider().opacity(0.5)
                        Button("Aggiungi programma…") { aggiungiProgramma() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                case .riunioni:
                    Gruppo(titolo: "Trascrizioni delle riunioni") {
                        Text((cartellaTesti.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(cartellaTesti.path)
                        HStack(spacing: 8) {
                            Button("Cambia cartella…") { scegliCartella() }
                            Button("Mostra nel Finder") { mostraCartella() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Gruppo(titolo: "All'inizio di una chiamata") {
                        Toggle(isOn: $chiediRiunione) {
                            Text("Chiedi se registrare").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .onChange(of: chiediRiunione) { Scelte.chiediRiunione = chiediRiunione }
                        Nota(testo: "Anche senza domanda Staysaid riconosce la chiamata: se registri a mano, il muto e la chiusura a fine chiamata funzionano come sempre.")
                        Divider().opacity(0.5)
                        Nota(testo: "Per questi programmi non chiede mai:")
                        ForEach(programmiSenzaDomanda, id: \.self) { programma in
                            Divider().opacity(0.5)
                            Riga(nome: ProgrammiInvio.nome(programma)) {
                                Button("Togli") { cambiaSenzaDomanda(programmiSenzaDomanda.filter { $0 != programma }) }
                            }
                        }
                        Divider().opacity(0.5)
                        Button("Aggiungi programma…") { aggiungiSenzaDomanda() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                    Gruppo(titolo: "Voci") {
                        Toggle(isOn: $riconosciVoci) {
                            Text("Riconosci le voci tra le riunioni").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .onChange(of: riconosciVoci) { cambiaRiconosciVoci() }
                        Nota(testo: "Quando dai un nome a una persona, Staysaid ricorda la sua voce e te la propone nelle riunioni dopo. Le impronte delle voci restano su questo Mac.")
                        if preparazioneVoci.stato == .inCorso {
                            HStack(spacing: 10) {
                                ProgressView(value: preparazioneVoci.frazione)
                                Nota(testo: "Scarico il modello delle voci…")
                            }
                        }
                        if case .errore = preparazioneVoci.stato {
                            Nota(testo: "Non riesco a scaricare il modello delle voci. Controlla la rete e riaccendi l'interruttore.", colore: .vermiglio)
                        }
                        Button("Cancella le impronte delle voci") { chiedeCancellaVoci = true }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Nota(testo: "Modello delle voci: WeSpeaker, pyannote e Fluid Inference, licenza CC-BY-4.0, convertito in Core ML.")
                    }

                    if riconosciVoci || !vociConosciute.isEmpty {
                        Gruppo(titolo: "Voci riconosciute") {
                            if vociConosciute.isEmpty {
                                Nota(testo: "Ancora nessuna. Dai un nome a una persona in una riunione: da lì Staysaid riconosce la sua voce.")
                            }
                            ForEach(vociConosciute) { voce in
                                HStack(spacing: 10) {
                                    Text(verbatim: voce.nome).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(voce.riunioni == 1 ? "In 1 riunione".loc : "In %d riunioni".loc(voce.riunioni))
                                        .foregroundStyle(Color.grigio)
                                    Button("Dimentica") {
                                        Task {
                                            await trascrizione?.dimenticaVoce(voce.nome)
                                            vociConosciute = await trascrizione?.vociConosciute() ?? []
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .help("Toglie l'impronta della voce. Il nome resta scritto nelle riunioni.".loc)
                                }
                            }
                        }
                    }

                case .recap:
                    if let scarichiRecap {
                        ImpostazioniRecap(modelli: Ambiente.modelliRecap, scarichi: scarichiRecap, ramGB: Ambiente.ramGB,
                                          motorePresente: FileManager.default.isExecutableFile(atPath: Ambiente.motoreRecap.path))
                    }

                case .generale:
                    Gruppo(titolo: "Permessi") {
                        Riga(nome: "Microfono") {
                            Stato(attivo: microfono == .authorized, testo: testoMicrofono)
                            if microfono == .notDetermined {
                                Button("Consenti") {
                                    Task {
                                        _ = await AVCaptureDevice.requestAccess(for: .audio)
                                        aggiorna()
                                    }
                                }
                            } else if microfono != .authorized {
                                Button("Apri Impostazioni") { apri("Privacy_Microphone") }
                            }
                        }
                        Divider().opacity(0.5)
                        Riga(nome: "Accessibilità") {
                            Stato(attivo: accessibilita, testo: accessibilita ? "Consentita" : "Da consentire")
                            if !accessibilita {
                                Button("Apri Impostazioni") { apri("Privacy_Accessibility") }
                            }
                        }
                        Divider().opacity(0.5)
                        Riga(nome: "Calendario, per i nomi delle riunioni") {
                            Stato(attivo: calendario == .fullAccess, testo: calendario == .fullAccess ? "Consentito" : "Da consentire")
                            if calendario == .notDetermined {
                                Button("Consenti") {
                                    Task {
                                        await CalendarioRiunioni.chiedi()
                                        aggiorna()
                                    }
                                }
                            } else if calendario != .fullAccess {
                                Button("Apri Impostazioni") { apri("Privacy_Calendars") }
                            }
                        }
                        Divider().opacity(0.5)
                        Riga(nome: "Audio delle chiamate") {
                            switch audioChiamate {
                            case .daProvare: Stato(attivo: false, testo: "Da provare")
                            case .inCorso: ProgressView().controlSize(.small)
                            case .funziona: Stato(attivo: true, testo: "Funziona")
                            case .nonFunziona: Stato(attivo: false, testo: "Non funziona")
                            }
                            Button("Prova") { provaAudio() }
                                .disabled(audioChiamate == .inCorso)
                            if audioChiamate == .nonFunziona {
                                Button("Apri Impostazioni") { apri("Privacy_AudioCapture") }
                            }
                        }
                    }

                    Gruppo(titolo: "Avvio") {
                        // A closure and not `set: cambiaLogin`: the method reference crashes the compiler (Swift 6.2.4).
                        Toggle(isOn: Binding(get: { login == .enabled }, set: { attivo in cambiaLogin(attivo) })) {
                            Text("Apri Staysaid all'accesso").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .tint(.vermiglio)
                        if login == .requiresApproval {
                            Riga(nome: "Da approvare in Elementi login.") {
                                Button("Apri") { SMAppService.openSystemSettingsLoginItems() }
                            }
                            .foregroundStyle(.secondary)
                        }
                        if let erroreLogin { Text(erroreLogin.loc).foregroundStyle(Color.vermiglio) }
                    }

                    Gruppo(titolo: "Lingua") {
                        Riga(nome: "Lingua di Staysaid") {
                            Picker("Lingua di Staysaid", selection: Binding(get: { lingua }, set: { nuova in
                                if nuova != lingua { linguaNuova = nuova }
                            })) {
                                ForEach(LinguaApp.allCases) { Text($0.nome).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        Nota(testo: "Per cambiare lingua Staysaid si chiude e si riapre.")
                    }

                case .avanzate:
                    Gruppo(titolo: "Modello") {
                        Riga(nome: "Cohere Transcribe 2 · grande · in locale") {
                            Stato(attivo: modelloPresente, testo: modelloPresente ? "Presente" : "Mancante")
                        }
                        if !modelloPresente {
                            Nota(testo: "Chiudi e riapri Staysaid: lo scarica al primo avvio.")
                        }
                        Divider().opacity(0.5)
                        Riga(nome: "Tieni il modello in memoria per") {
                            Picker("Tieni il modello in memoria per", selection: $minutiModello) {
                                Text("1 minuto").tag(1)
                                Text("10 minuti").tag(10)
                                Text("1 ora").tag(60)
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: minutiModello) { Scelte.minutiModello = minutiModello }
                        }
                        Nota(testo: "Dopo una dettatura il modello resta pronto e occupa più di 2 GB di memoria. Passato questo tempo Staysaid lo libera; se il Mac è a corto di memoria lo libera prima.")
                        Divider().opacity(0.5)
                        Riga(nome: "Nemotron 3 Diarization · parlanti") {
                            Stato(attivo: parlantiPresente, testo: parlantiPresente ? "Presente" : "Mancante")
                        }
                        if !parlantiPresente {
                            // The meeting engine only looks for it at launch.
                            Nota(testo: "Senza questo modello le riunioni non distinguono le persone. Chiudi e riapri Staysaid: lo scarica al primo avvio.")
                        }
                    }

                    Gruppo(titolo: "Assistenti AI") {
                        Riga(nome: "Claude Code") {
                            Button((copiatoPer == "code" ? "Copiato" : "Copia il comando").loc) { copia("claude mcp add staysaid -- \"\(Self.serverAssistenti)\"", per: "code") }
                        }
                        Nota(testo: "Incollalo nel Terminale: da quel momento Claude Code può cercare e leggere le tue riunioni e salvarne il recap. Non può cambiare altro.")
                        Divider().opacity(0.5)
                        Riga(nome: "Claude, Cursor e gli altri") {
                            Button((copiatoPer == "json" ? "Copiata" : "Copia la configurazione").loc) {
                                copia("{\n  \"mcpServers\": {\n    \"staysaid\": { \"command\": \"\(Self.serverAssistenti)\" }\n  }\n}", per: "json")
                            }
                        }
                        Nota(testo: "Va nel file di configurazione MCP dell'assistente. L'assistente legge solo le riunioni già trascritte, sul tuo Mac, e solo quando glielo chiedi: quello che legge lo manda poi al suo servizio, come ogni testo che gli dai.")
                    }

                    Gruppo(titolo: "Comandi da fuori") {
                        Toggle(isOn: $comandiEsterni) {
                            Text("Accetta comandi da altri programmi").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .onChange(of: comandiEsterni) { Scelte.comandiEsterni = comandiEsterni }
                        Nota(testo: "Comandi rapidi e altri programmi possono avviare e fermare dettatura e riunioni aprendo un indirizzo. È spento di base perché un indirizzo lo può aprire anche una pagina web.")
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(["staysaid://dictation/toggle", "staysaid://meeting/start", "staysaid://meeting/stop", "staysaid://open/meetings"], id: \.self) { indirizzo in
                                Text(verbatim: indirizzo)
                            }
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color.inchiostro.opacity(0.75))
                        .textSelection(.enabled)
                    }

                    Gruppo(titolo: "Primo avvio") {
                        Riga(nome: "Rivedi la presentazione e la guida") {
                            Button("Rivedi") { preparazione.ricomincia() }
                        }
                        Nota(testo: "Non cambia niente: permessi, modelli e riunioni restano come sono.")
                        Divider().opacity(0.5)
                        Riga(nome: "Ricomincia da zero") {
                            Button("Azzera i permessi…") { chiedeAzzera = true }
                        }
                        Nota(testo: "Toglie a Staysaid tutti i permessi di macOS e la riapre dal primo passo, come su un Mac nuovo. Dettature, riunioni e modelli restano.")
                    }

                    Text("Cohere Transcribe 2.0 (Apache 2.0), Nemotron 3 Diarization di NVIDIA (OpenMDW 1.1), transcribe.cpp (MIT), llama.cpp (MIT), Gemma 4 E4B di Google (Apache 2.0), Qwen 3.5 4B di Alibaba (Apache 2.0).")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)

                case .aiuto:
                    SchedaAiuto()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.never)
        .sfumaBordi()
        }
        .onChange(of: aiuto, initial: true) { if aiuto { scheda = .aiuto; aiuto = false } else if avanzateSubito, scheda == .dettatura { scheda = .avanzate } else if vociSubito, scheda == .dettatura { scheda = .riunioni } }
        .onChange(of: schedaRecap, initial: true) { if schedaRecap { scheda = .recap; schedaRecap = false } }
        // Here and not on the group, and also on appear: the download can finish while you are looking elsewhere.
        .onChange(of: preparazioneVoci.stato, initial: true) { seguiScaricamentoVoci() }
        .confirmationDialog("Cancello tutte le impronte delle voci?", isPresented: $chiedeCancellaVoci, titleVisibility: .visible) {
            Button("Cancella le impronte", role: .destructive) {
                Task { await trascrizione?.cancellaVoci() }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("I nomi già scritti nelle riunioni restano. Staysaid non riconoscerà più le voci finché non dai di nuovo un nome.")
        }
        .confirmationDialog("Staysaid si riavvia per cambiare lingua.", isPresented: Binding(get: { linguaNuova != nil }, set: { if !$0 { linguaNuova = nil } }), titleVisibility: .visible) {
            Button("Riavvia") {
                linguaNuova?.salva()
                Ambiente.riavvia()
            }
            Button("Annulla", role: .cancel) {}
        }
        .confirmationDialog("Tolgo a Staysaid tutti i permessi e ricomincio dal primo passo?", isPresented: $chiedeAzzera, titleVisibility: .visible) {
            Button("Azzera e riavvia", role: .destructive) {
                Ambiente.azzeraPermessi()
                preparazione.ricomincia()
                Ambiente.riavvia()
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Dovrai ridare microfono, Accessibilità, audio delle chiamate e calendario.")
        }
        .task {
            while !Task.isCancelled {
                aggiorna()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Turning it off only stops the download: voice prints and model stay.
    private func cambiaRiconosciVoci() {
        Scelte.riconosciVoci = riconosciVoci
        if !riconosciVoci {
            if preparazioneVoci.stato == .inCorso { preparazioneVoci.ferma() }
        } else if !Ambiente.modelloVociPresente {
            preparazioneVoci.scarica()
        } else {
            trascrizione?.recuperaVoci()
        }
    }

    private func seguiScaricamentoVoci() {
        switch preparazioneVoci.stato {
        case .fatto:
            if riconosciVoci { trascrizione?.recuperaVoci() }
        case .errore:
            riconosciVoci = false
            Scelte.riconosciVoci = false
        case .daFare:
            // App quit or stopped halfway with the switch back on: resumes from the partial file.
            if riconosciVoci, !Ambiente.modelloVociPresente { preparazioneVoci.scarica() }
        case .inCorso:
            break
        }
    }

    private var testoMicrofono: String {
        switch microfono {
        case .authorized: "Consentito"
        case .notDetermined: "Da chiedere"
        default: "Negato"
        }
    }

    private func aggiorna() {
        microfono = AVCaptureDevice.authorizationStatus(for: .audio)
        accessibilita = AXIsProcessTrusted()
        calendario = CalendarioRiunioni.permesso
        login = SMAppService.mainApp.status
        microfoni = Microfoni.elenco()
        modelloPresente = FileManager.default.fileExists(atPath: Ambiente.modello.path)
        parlantiPresente = FileManager.default.fileExists(atPath: Ambiente.modelloParlanti.path)
        if scheda == .riunioni { Task { vociConosciute = await trascrizione?.vociConosciute() ?? [] } }
    }

    private func scegliCartella() {
        let pannello = NSOpenPanel()
        pannello.canChooseDirectories = true
        pannello.canChooseFiles = false
        pannello.canCreateDirectories = true
        pannello.allowsMultipleSelection = false
        pannello.directoryURL = cartellaTesti
        pannello.prompt = "Scegli".loc
        guard pannello.runModal() == .OK, let url = pannello.url else { return }
        CartellaTesti.url = url
        cartellaTesti = url
    }

    private func cambiaProgrammi(_ nuovi: [String]) {
        ProgrammiInvio.lista = nuovi
        programmiInvio = nuovi
    }

    private func aggiungiProgramma() {
        guard let identificativo = scegliProgramma(), !programmiInvio.contains(identificativo) else { return }
        cambiaProgrammi(programmiInvio + [identificativo])
    }

    private func cambiaSenzaDomanda(_ nuovi: [String]) {
        ProgrammiSenzaDomanda.lista = nuovi
        programmiSenzaDomanda = nuovi
    }

    private func aggiungiSenzaDomanda() {
        guard let identificativo = scegliProgramma(), !programmiSenzaDomanda.contains(identificativo) else { return }
        cambiaSenzaDomanda(programmiSenzaDomanda + [identificativo])
    }

    /// The app picker: the bundle identifier of the chosen program, nil if cancelled.
    private func scegliProgramma() -> String? {
        let pannello = NSOpenPanel()
        pannello.allowedContentTypes = [.application]
        pannello.allowsMultipleSelection = false
        pannello.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        pannello.prompt = "Aggiungi".loc
        guard pannello.runModal() == .OK, let url = pannello.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    /// If the folder does not exist yet, it is created here.
    private func mostraCartella() {
        do {
            try FileManager.default.createDirectory(at: cartellaTesti, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([cartellaTesti])
        } catch {
            NSSound.beep()
        }
    }

    private func provaAudio() {
        audioChiamate = .inCorso
        Task {
            let funziona = await RegistratoreSistema.provaPermesso()
            audioChiamate = funziona ? .funziona : .nonFunziona
            UserDefaults.standard.set(funziona, forKey: Self.chiaveAudio)
        }
    }

    private func cambiaLogin(_ attivo: Bool) {
        do {
            if attivo { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            erroreLogin = nil
        } catch {
            erroreLogin = attivo ? "Non riesco ad attivare l'avvio all'accesso." : "Non riesco a togliere l'avvio all'accesso."
        }
        login = SMAppService.mainApp.status
    }

    private func apri(_ pannello: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pannello)") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct Stato: View {
    let attivo: Bool
    let testo: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: attivo ? "checkmark" : "exclamationmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(attivo ? Color.inchiostro : Color.vermiglio)
            Text(testo.loc)
        }
    }
}

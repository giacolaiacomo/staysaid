import SwiftUI
import VoceCore

/// The dictionary: in the column you add a word and try a sentence, on the right the list in alphabetical order.
/// One row per word, still readable with a hundred of them; a click opens it for editing.
struct VistaDizionario: View {
    let archivio: Archivio
    /// Previews only: the name of the word to show open.
    var apriParola: String?
    /// Previews only: opens on the quick texts.
    var testiRapidi = false
    @State private var modo: Modo
    @State private var parole: [ParolaDizionario] = []
    @State private var caricato = false
    @State private var ricerca = ""
    @State private var aperta: UUID?
    @State private var sentito = ""
    @State private var scritto = ""
    @State private var frase = ""
    @FocusState private var campo: Campo?
    private enum Campo { case sentito, scritto }

    init(archivio: Archivio, apriParola: String? = nil, testiRapidi: Bool = false) {
        self.archivio = archivio
        self.apriParola = apriParola
        self.testiRapidi = testiRapidi
        _modo = State(initialValue: testiRapidi ? .rapidi : .parole)
    }

    var body: some View {
        if modo == .rapidi {
            VistaTestiRapidi(archivio: archivio, modo: $modo)
        } else {
            vistaParole
        }
    }

    private var vistaParole: some View {
        HStack(spacing: 0) {
            colonna
            VStack(spacing: 10) {
                HStack {
                    Text(parole.count == 1 ? "1 parola".loc : "%d parole".loc(parole.count))
                        .font(.system(size: 13)).foregroundStyle(Color.grigio)
                    Spacer()
                    CampoRicerca(testo: $ricerca, invito: "Cerca una parola").frame(width: 244)
                }
                .padding(.horizontal, 24)
                .padding(.top, 30)
                elenco
            }
        }
        .task {
            parole = [ParolaDizionario](await archivio.dizionario())
            caricato = true
            if let apriParola { aperta = parole.first { $0.scritto == apriParola }?.id }
        }
        .task(id: parole) {
            guard caricato else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await salva()
        }
        .onDisappear { Task { await salva() } }
    }

    private var colonna: some View {
        Colonna(titolo: "Dizionario") {
            SceltaDizionario(modo: $modo)
            Text("I nomi e le parole che Staysaid sbaglia: da qui in poi le scrive come vuoi tu.")
                .font(.system(size: 12.5)).lineSpacing(2).foregroundStyle(Color.grigio)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)

            TitolettoColonna(testo: "Nuova parola")
            VStack(alignment: .leading, spacing: 8) {
                CampoParola(invito: "Staysaid scrive…", testo: $sentito)
                    .focused($campo, equals: .sentito)
                    .onSubmit { campo = .scritto }
                CampoParola(invito: "Deve scrivere…", testo: $scritto)
                    .focused($campo, equals: .scritto)
                    .onSubmit(aggiungi)
                Button(action: aggiungi) {
                    HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 11, weight: .bold)); Text("Aggiungi parola") }
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PulsanteCapsula())
                .disabled(!pronta).opacity(pronta ? 1 : 0.5)
            }
            .padding(.horizontal, 16)

            TitolettoColonna(testo: "Prova una frase")
            VStack(alignment: .leading, spacing: 8) {
                CampoParola(invito: "Scrivila con l'errore", testo: $frase)
                let corretta = parole.dizionario.applica(a: frase)
                Group {
                    if frase.isEmpty {
                        Text("Qui vedi come la scriverebbe Staysaid.").foregroundStyle(Color.grigio)
                    } else if corretta == frase {
                        Text("Nessuna parola del dizionario: resta così.").foregroundStyle(Color.grigio)
                    } else {
                        Text(verbatim: corretta).fontWeight(.semibold).textSelection(.enabled)
                    }
                }
                .font(.system(size: 12.5)).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var elenco: some View {
        let cerca = ricerca.trimmingCharacters(in: .whitespaces)
        let visibili = parole.inOrdine(cercando: cerca)
        if caricato && visibili.isEmpty {
            VStack {
                Spacer()
                if parole.isEmpty {
                    Vuoto(titolo: "Dizionario vuoto", simbolo: "character.book.closed",
                          descrizione: "Aggiungi a sinistra la prima parola che la trascrizione sbaglia.")
                } else {
                    Vuoto(titolo: "Nessun risultato", simbolo: "magnifyingglass", descrizione: "Nessuna parola contiene «%@».".loc(ricerca))
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { scorri in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibili) { parola in
                            RigaParola(parola: parola, aperta: aperta == parola.id, prima: parola.id == visibili.first?.id) {
                                aperta = aperta == parola.id ? nil : parola.id
                            } cambia: { nuova in
                                if let n = parole.firstIndex(where: { $0.id == nuova.id }) { parole[n] = nuova }
                            } aggiungi: { modo in
                                parole.aggiungi(sentito: modo, scritto: parola.scritto)
                            } elimina: {
                                parole.removeAll { $0.id == parola.id }
                            }
                            .id(parola.id)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
                    .padding(.horizontal, 24)
                    .padding(.top, 6)
                    .padding(.bottom, 28)
                }
                .scrollIndicators(.never)
                .onChange(of: aperta) { if let aperta { withAnimation { scorri.scrollTo(aperta) } } }
            }
        }
    }

    private var pronta: Bool {
        !sentito.trimmingCharacters(in: .whitespaces).isEmpty && !scritto.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func aggiungi() {
        guard parole.aggiungi(sentito: sentito, scritto: scritto) else { return }
        // The word just added is visible right away, wherever it falls in alphabetical order.
        ricerca = ""
        let forma = scritto.trimmingCharacters(in: .whitespacesAndNewlines)
        aperta = parole.first { $0.scritto == forma }?.id
        sentito = ""; scritto = ""
        campo = .sentito
    }

    private func salva() async {
        guard caricato else { return }
        try? await archivio.salva(parole.dizionario)
    }
}

/// Closed: the right word and its mistakes on one line. Open: name and mistakes can be edited.
private struct RigaParola: View {
    let parola: ParolaDizionario
    let aperta: Bool
    let prima: Bool
    let tocca: () -> Void
    let cambia: (ParolaDizionario) -> Void
    let aggiungi: (String) -> Void
    let elimina: () -> Void
    @State private var nome = ""
    @State private var modo = ""
    @State private var aggiunge = false
    @State private var sopra = false
    @FocusState private var nelNome: Bool
    @FocusState private var nelModo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !prima { Rectangle().fill(Color.inchiostro.opacity(0.07)).frame(height: 1).padding(.leading, 16) }
            Button(action: tocca) {
                HStack(spacing: 12) {
                    Text(verbatim: parola.scritto).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .frame(width: 170, alignment: .leading)
                    Text(verbatim: aperta ? "" : parola.sentiti.joined(separator: ", "))
                        .font(.system(size: 13)).foregroundStyle(Color.grigio).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.grigio.opacity(sopra || aperta ? 1 : 0.4))
                        .rotationEffect(.degrees(aperta ? 90 : 0))
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(parola.scritto): \(parola.sentiti.joined(separator: ", "))")
            if aperta { modifica }
        }
        .background(aperta ? Color.carta.opacity(0.45) : sopra ? Color.carta.opacity(0.3) : .clear)
        .onHover { sopra = $0 }
        .onChange(of: parola.scritto, initial: true) { nome = parola.scritto }
    }

    private var modifica: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Si scrive").font(.system(size: 12.5)).foregroundStyle(Color.grigio).frame(width: 78, alignment: .leading)
                TextField("", text: $nome)
                    .textFieldStyle(.plain).font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 10).frame(width: 240, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white))
                    .focused($nelNome)
                    .onSubmit { nelNome = false }
                    .onChange(of: nelNome) { _, dentro in if !dentro { rinomina() } }
                    .accessibilityLabel("Si scrive")
                Spacer(minLength: 0)
                Azione(simbolo: "trash", nome: "Elimina", azione: elimina)
            }
            HStack(alignment: .top, spacing: 10) {
                Text("Al posto di").font(.system(size: 12.5)).foregroundStyle(Color.grigio).frame(width: 78, height: 26, alignment: .leading)
                errori
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.top, 2).padding(.bottom, 14)
        .onDisappear(perform: rinomina)
    }

    private var errori: some View {
        ACapo(spazio: 6) {
            ForEach(parola.sentiti, id: \.self) { s in
                HStack(spacing: 5) {
                    Text(verbatim: s).lineLimit(1)
                    // The last mistake can't be removed: without it the word would be useless. That's what the trash is for.
                    if parola.sentiti.count > 1 {
                        Button {
                            var nuova = parola
                            nuova.sentiti.removeAll { $0 == s }
                            cambia(nuova)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.grigio)
                                .frame(width: 14, height: 14).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Togli %@".loc(s))
                    }
                }
                .capsulaParola(piena: true)
            }
            if aggiunge {
                TextField("sentita così".loc, text: $modo)
                    .textFieldStyle(.plain).frame(width: 100)
                    .focused($nelModo)
                    .onSubmit(conferma)
                    .onExitCommand { modo = ""; aggiunge = false }
                    .onChange(of: nelModo) { _, dentro in if !dentro { conferma() } }
                    .capsulaParola(piena: true)
            } else {
                Button { aggiunge = true; nelModo = true } label: {
                    HStack(spacing: 4) { Image(systemName: "plus").font(.system(size: 9, weight: .bold)); Text("Altro errore") }
                        .foregroundStyle(Color.vermiglio)
                        .capsulaParola(piena: false)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func rinomina() {
        let pulito = nome.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pulito.isEmpty else { nome = parola.scritto; return }
        guard pulito != parola.scritto else { return }
        var nuova = parola
        nuova.scritto = pulito
        cambia(nuova)
    }

    private func conferma() {
        let nuovo = modo
        modo = ""; aggiunge = false
        if !nuovo.trimmingCharacters(in: .whitespaces).isEmpty { aggiungi(nuovo) }
    }
}

private extension View {
    func capsulaParola(piena: Bool) -> some View {
        font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(piena ? Color.white : .clear))
            .overlay(Capsule().strokeBorder(Color.vermiglio.opacity(piena ? 0 : 0.35)))
    }
}

/// Lays out the views in a row and wraps when space runs out.
private struct ACapo: Layout {
    let spazio: CGFloat

    private func posti(_ viste: Subviews, larghezza: CGFloat) -> (punti: [CGRect], misura: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, alta: CGFloat = 0, larga: CGFloat = 0
        var punti: [CGRect] = []
        for v in viste {
            var m = v.sizeThatFits(.unspecified)
            m.width = min(m.width, larghezza)
            if x > 0, x + m.width > larghezza { x = 0; y += alta + spazio; alta = 0 }
            punti.append(CGRect(origin: CGPoint(x: x, y: y), size: m))
            x += m.width + spazio
            alta = max(alta, m.height); larga = max(larga, x - spazio)
        }
        return (punti, CGSize(width: larga, height: y + alta))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        posti(subviews, larghezza: proposal.width ?? .infinity).misura
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, r) in zip(subviews, posti(subviews, larghezza: bounds.width).punti) {
            v.place(at: CGPoint(x: bounds.minX + r.minX, y: bounds.minY + r.minY), proposal: ProposedViewSize(r.size))
        }
    }
}

/// Lightweight text field inside a card.
struct CampoParola: View {
    let invito: String
    @Binding var testo: String

    var body: some View {
        TextField(invito.loc, text: $testo)
            .textFieldStyle(.plain)
            .font(.system(size: 13.5))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white))
    }
}

import SwiftUI
import VoceCore

/// Il dizionario: in alto si aggiunge una parola e si prova una frase, sotto una scheda per ogni parola giusta.
struct VistaDizionario: View {
    let archivio: Archivio
    @State private var parole: [ParolaDizionario] = []
    @State private var caricato = false
    @State private var testi: [String] = []
    @State private var sentito = ""
    @State private var scritto = ""
    @State private var frase = ""
    @FocusState private var campo: Campo?
    private enum Campo { case sentito, scritto }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Dizionario").font(Caratteri.titolo(24, peso: 750)).tracking(-0.4)
                Text("I nomi e le parole che Vocely sbaglia: da qui in poi le scrive come vuoi tu.")
                    .font(.system(size: 13)).foregroundStyle(Color.grigio).padding(.top, 4)

                HStack(alignment: .top, spacing: 14) { nuova; prova }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 18)

                HStack(alignment: .firstTextBaseline) {
                    Text("Le tue parole").font(.system(size: 14, weight: .bold))
                    Spacer()
                    if !parole.isEmpty {
                        Text(verbatim: "\(parole.count)").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Color.grigio)
                    }
                }
                .padding(.horizontal, 4).padding(.top, 26).padding(.bottom, 10)

                if caricato && parole.isEmpty {
                    Vuoto(titolo: "Dizionario vuoto", simbolo: "character.book.closed",
                          descrizione: "Aggiungi qui sopra la prima parola che la trascrizione sbaglia.")
                        .scheda()
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                        ForEach($parole) { $parola in
                            SchedaParola(parola: $parola, volte: parola.conta(in: testi)) { modo in
                                parole.aggiungi(sentito: modo, scritto: parola.scritto)
                            } elimina: {
                                let id = parola.id
                                parole.removeAll { $0.id == id }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 30)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .task {
            parole = [ParolaDizionario](await archivio.dizionario())
            testi = await archivio.dettature().compactMap(\.testo)
            caricato = true
        }
        .task(id: parole) {
            guard caricato else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await salva()
        }
        .onDisappear { Task { await salva() } }
    }

    private var nuova: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Nuova parola").font(.system(size: 14, weight: .bold))
            HStack(spacing: 8) {
                CampoParola(invito: "Vocely scrive…", testo: $sentito)
                    .focused($campo, equals: .sentito)
                    .onSubmit { campo = .scritto }
                Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.vermiglio)
                CampoParola(invito: "Deve scrivere…", testo: $scritto)
                    .focused($campo, equals: .scritto)
                    .onSubmit(aggiungi)
            }
            Button(action: aggiungi) {
                HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 11, weight: .bold)); Text("Aggiungi parola") }
            }
            .buttonStyle(PulsanteCapsula())
            .disabled(!pronta).opacity(pronta ? 1 : 0.5)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .scheda(margine: 16)
    }

    private var prova: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Prova una frase").font(.system(size: 14, weight: .bold))
            CampoParola(invito: "Scrivila con l'errore", testo: $frase)
            let corretta = parole.dizionario.applica(a: frase)
            Group {
                if frase.isEmpty {
                    Text("Qui vedi come la scriverebbe Vocely.").foregroundStyle(Color.grigio)
                } else if corretta == frase {
                    Text("Nessuna parola del dizionario: resta così.").foregroundStyle(Color.grigio)
                } else {
                    Text(verbatim: corretta).fontWeight(.semibold).textSelection(.enabled)
                }
            }
            .font(.system(size: 13.5)).lineLimit(3)
            .padding(.leading, 10).padding(.top, 6)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .scheda(margine: 16)
    }

    private var pronta: Bool {
        !sentito.trimmingCharacters(in: .whitespaces).isEmpty && !scritto.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func aggiungi() {
        guard parole.aggiungi(sentito: sentito, scritto: scritto) else { return }
        sentito = ""; scritto = ""
        campo = .sentito
    }

    private func salva() async {
        guard caricato else { return }
        try? await archivio.salva(parole.dizionario)
    }
}

/// Una parola giusta, quante volte e' uscita nelle dettature e i modi in cui viene sentita.
private struct SchedaParola: View {
    @Binding var parola: ParolaDizionario
    let volte: Int
    let aggiungi: (String) -> Void
    let elimina: () -> Void
    @State private var nome = ""
    @State private var modo = ""
    @State private var aggiunge = false
    @State private var sopra = false
    @FocusState private var nelNome: Bool
    @FocusState private var nelModo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TextField("", text: $nome)
                    .textFieldStyle(.plain)
                    .font(Caratteri.titolo(18, peso: 700))
                    .focused($nelNome)
                    .onSubmit { nelNome = false }
                    .onChange(of: nelNome) { _, dentro in if !dentro { rinomina() } }
                    .accessibilityLabel("Come si scrive")
                Azione(simbolo: "trash", nome: "Elimina", azione: elimina).opacity(sopra ? 1 : 0.35)
            }
            Text(volte == 0 ? "Non ancora dettata".loc : volte == 1 ? "1 volta nelle dettature".loc : "%d volte nelle dettature".loc(volte))
                .font(.system(size: 12)).foregroundStyle(Color.grigio).padding(.top, -6)

            ACapo(spazio: 6) {
                ForEach(parola.sentiti, id: \.self) { s in
                    HStack(spacing: 5) {
                        Text(verbatim: s).lineLimit(1)
                        // L'ultimo modo non si toglie: senza, la parola non servirebbe. Per quello c'e' il cestino.
                        if parola.sentiti.count > 1 {
                            Button { parola.sentiti.removeAll { $0 == s } } label: {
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
                        .textFieldStyle(.plain).frame(width: 90)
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
        .frame(maxHeight: .infinity, alignment: .top)
        .scheda(margine: 16)
        .onHover { sopra = $0 }
        .onAppear { nome = parola.scritto }
    }

    private func rinomina() {
        let pulito = nome.trimmingCharacters(in: .whitespacesAndNewlines)
        if pulito.isEmpty { nome = parola.scritto } else if pulito != parola.scritto { parola.scritto = pulito }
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
            .background(Capsule().fill(piena ? Color.carta : .clear))
            .overlay(Capsule().strokeBorder(Color.vermiglio.opacity(piena ? 0 : 0.35)))
    }
}

/// Mette le viste in fila e va a capo quando lo spazio finisce.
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

/// Campo di testo leggero dentro una scheda.
private struct CampoParola: View {
    let invito: String
    @Binding var testo: String

    var body: some View {
        TextField(invito.loc, text: $testo)
            .textFieldStyle(.plain)
            .font(.system(size: 13.5))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.carta.opacity(0.7)))
    }
}

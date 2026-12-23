import SwiftUI
import VoceCore

/// Which of the two dictionary lists is on screen.
enum Modo { case parole, rapidi }

/// The two-way switch at the top of the dictionary column, the same for both lists.
struct SceltaDizionario: View {
    @Binding var modo: Modo

    var body: some View {
        HStack(spacing: 4) {
            voce("Parole", .parole)
            voce("Testi rapidi", .rapidi)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func voce(_ nome: String, _ valore: Modo) -> some View {
        let scelta = modo == valore
        return Button { modo = valore } label: {
            Text(nome.loc)
                .font(.system(size: 12.5, weight: scelta ? .semibold : .regular))
                .foregroundStyle(scelta ? Color.inchiostro : Color.grigio)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(scelta ? Color.white : .clear)
                    .shadow(color: .black.opacity(scelta ? 0.08 : 0), radius: 3, y: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(scelta ? .isSelected : [])
    }
}

/// Quick texts: in the column you add a key phrase with its long text, on the right the list in alphabetical order.
struct VistaTestiRapidi: View {
    let archivio: Archivio
    @Binding var modo: Modo
    @State private var testi: [TestoRapido] = []
    @State private var caricato = false
    @State private var ricerca = ""
    /// The open row as it is being edited. `testi` takes it in only when the row closes,
    /// so the row doesn't move or drop out of the search while you type.
    @State private var bozza: TestoRapido?
    @State private var nuovaFrase = ""
    @State private var nuovoTesto = ""
    @FocusState private var campo: Campo?
    private enum Campo { case frase, testo }

    var body: some View {
        HStack(spacing: 0) {
            colonna
            VStack(spacing: 10) {
                HStack {
                    Text(testi.count == 1 ? "1 testo".loc : "%d testi".loc(testi.count))
                        .font(.system(size: 13)).foregroundStyle(Color.grigio)
                    Spacer()
                    CampoRicerca(testo: $ricerca, invito: "Cerca un testo").frame(width: 244)
                }
                .padding(.horizontal, 24)
                .padding(.top, 30)
                elenco
            }
        }
        .task {
            testi = await archivio.testiRapidi()
            caricato = true
        }
        .task(id: aggiornati) {
            guard caricato else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await salva(aggiornati)
        }
        .onDisappear {
            // Read now: the view's state goes away with the view.
            guard caricato else { return }
            let ultimi = aggiornati
            Task { await salva(ultimi) }
        }
    }

    private var colonna: some View {
        Colonna(titolo: "Dizionario") {
            SceltaDizionario(modo: $modo)
            Text("Dici una parola o una frase e Staysaid scrive un testo lungo: una firma, un indirizzo, una risposta che ripeti spesso.")
                .font(.system(size: 12.5)).lineSpacing(2).foregroundStyle(Color.grigio)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)

            TitolettoColonna(testo: "Nuovo testo rapido")
            VStack(alignment: .leading, spacing: 8) {
                CampoParola(invito: "Quando dici…", testo: $nuovaFrase)
                    .focused($campo, equals: .frase)
                    .onSubmit { campo = .testo }
                CampoLungo(invito: "Staysaid scrive…", testo: $nuovoTesto, alto: 110)
                    .focused($campo, equals: .testo)
                Button(action: aggiungi) {
                    HStack(spacing: 6) { Image(systemName: "plus").font(.system(size: 11, weight: .bold)); Text("Aggiungi testo") }
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PulsanteCapsula())
                .disabled(!pronto).opacity(pronto ? 1 : 0.5)
                Text("Vale solo in dettatura, e solo se dici la frase da sola: dentro una frase più lunga non succede niente.")
                    .font(.system(size: 11.5)).foregroundStyle(Color.grigio)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var elenco: some View {
        let visibili = inOrdine(cercando: ricerca.trimmingCharacters(in: .whitespaces))
        if caricato && visibili.isEmpty {
            VStack {
                Spacer()
                if testi.isEmpty {
                    Vuoto(titolo: "Nessun testo rapido", simbolo: "text.badge.plus",
                          descrizione: "Aggiungi a sinistra la prima frase: per esempio «firma» per la tua firma.")
                } else {
                    Vuoto(titolo: "Nessun risultato", simbolo: "magnifyingglass", descrizione: "Nessun testo contiene «%@».".loc(ricerca))
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { scorri in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibili) { rapido in
                            RigaRapida(rapido: rapido, aperta: bozza?.id == rapido.id, prima: rapido.id == visibili.first?.id,
                                       frase: bozzaFrase(rapido.id), testo: bozzaTesto(rapido.id)) {
                                if bozza?.id == rapido.id { chiudi() } else { apri(rapido.id) }
                            } elimina: {
                                bozza = nil
                                testi.removeAll { $0.id == rapido.id }
                            }
                            .id(rapido.id)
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
                // `initial`: the list can be born with the row already open, when it replaces `Vuoto`.
                .onChange(of: bozza?.id, initial: true) {
                    guard let id = bozza?.id else { return }
                    // Next turn: a list that has only just appeared is not laid out yet.
                    Task { withAnimation { scorri.scrollTo(id) } }
                }
            }
        }
    }

    /// Alphabetical by key phrase; the search looks at phrase and text.
    private func inOrdine(cercando cerca: String) -> [TestoRapido] {
        testi
            .filter { cerca.isEmpty || $0.frase.localizedStandardContains(cerca) || $0.testo.localizedStandardContains(cerca) }
            .sorted { $0.frase.localizedCaseInsensitiveCompare($1.frase) == .orderedAscending }
    }

    /// The list with the open row's edits in it. A field left empty keeps what it had before.
    private var aggiornati: [TestoRapido] {
        guard let bozza, let n = testi.firstIndex(where: { $0.id == bozza.id }) else { return testi }
        var lista = testi
        let frase = bozza.frase.trimmingCharacters(in: .whitespacesAndNewlines)
        let testo = bozza.testo.trimmingCharacters(in: .whitespacesAndNewlines)
        if !frase.isEmpty { lista[n].frase = frase }
        if !testo.isEmpty { lista[n].testo = testo }
        return lista
    }

    // The id check keeps a row that is closing from writing into the one just opened.
    private func bozzaFrase(_ id: UUID) -> Binding<String> {
        Binding(get: { bozza?.id == id ? bozza?.frase ?? "" : "" },
                set: { if bozza?.id == id { bozza?.frase = $0 } })
    }

    private func bozzaTesto(_ id: UUID) -> Binding<String> {
        Binding(get: { bozza?.id == id ? bozza?.testo ?? "" : "" },
                set: { if bozza?.id == id { bozza?.testo = $0 } })
    }

    private func chiudi() {
        testi = aggiornati
        bozza = nil
    }

    private func apri(_ id: UUID) {
        chiudi()
        bozza = testi.first { $0.id == id }
    }

    private var pronto: Bool {
        caricato
            && !nuovaFrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !nuovoTesto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func aggiungi() {
        guard pronto else { return }
        let frase = nuovaFrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let testo = nuovoTesto.trimmingCharacters(in: .whitespacesAndNewlines)
        chiudi()
        // Same key phrase as far as dictation can tell: update that one instead of adding a second.
        let id: UUID
        if let n = testi.firstIndex(where: { TestiRapidi.espandi(frase, con: [$0]) != nil }) {
            testi[n].testo = testo
            id = testi[n].id
        } else {
            let nuovo = TestoRapido(frase: frase, testo: testo)
            testi.append(nuovo)
            id = nuovo.id
        }
        ricerca = ""
        apri(id)
        nuovaFrase = ""; nuovoTesto = ""
        campo = .frase
    }

    private func salva(_ lista: [TestoRapido]) async {
        try? await archivio.salva(testiRapidi: lista.filter { !$0.frase.isEmpty && !$0.testo.isEmpty })
    }
}

/// Closed: the key phrase and the start of its text on one line. Open: both can be edited.
private struct RigaRapida: View {
    let rapido: TestoRapido
    let aperta: Bool
    let prima: Bool
    @Binding var frase: String
    @Binding var testo: String
    let tocca: () -> Void
    let elimina: () -> Void
    @State private var sopra = false

    var body: some View {
        let inRiga = rapido.testo.components(separatedBy: .newlines).joined(separator: " ")
        VStack(alignment: .leading, spacing: 0) {
            if !prima { Rectangle().fill(Color.inchiostro.opacity(0.07)).frame(height: 1).padding(.leading, 16) }
            Button(action: tocca) {
                HStack(spacing: 12) {
                    Text(verbatim: rapido.frase).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .frame(width: 170, alignment: .leading)
                    Text(verbatim: aperta ? "" : inRiga)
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
            .accessibilityLabel("\(rapido.frase): \(inRiga)")
            if aperta { modifica }
        }
        .background(aperta ? Color.carta.opacity(0.45) : sopra ? Color.carta.opacity(0.3) : .clear)
        .onHover { sopra = $0 }
    }

    private var modifica: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Quando dici…".loc, text: $frase)
                .textFieldStyle(.plain).font(.system(size: 13.5, weight: .semibold))
                .padding(.horizontal, 10).frame(width: 240, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white))
                .accessibilityLabel("Quando dici…".loc)
            CampoLungo(invito: "Staysaid scrive…", testo: $testo, alto: 120)
            HStack {
                Spacer(minLength: 0)
                Azione(simbolo: "trash", nome: "Elimina", azione: elimina)
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.top, 2).padding(.bottom, 14)
    }
}

/// Multi-line field with the look of `CampoParola`.
private struct CampoLungo: View {
    let invito: String
    @Binding var testo: String
    let alto: CGFloat

    var body: some View {
        TextEditor(text: $testo)
            .font(.system(size: 13.5))
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 5)
            .padding(.vertical, 8)
            .frame(height: alto)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white))
            .overlay(alignment: .topLeading) {
                if testo.isEmpty {
                    Text(invito.loc)
                        .font(.system(size: 13.5)).foregroundStyle(Color.grigio.opacity(0.6))
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(invito.loc)
    }
}

import AppKit
import SwiftUI
import VoceCore

/// The switch between the transcript and the recap, in the meeting reader.
struct SelettoreLettore: View {
    @Binding var modo: ModoLettore
    /// A recap is on disk: the segment says so with a dot, also while the transcript is showing.
    var haRecap = false

    var body: some View {
        HStack(spacing: 3) {
            voce("Testo", "text.alignleft", .testo)
            voce("Recap", "list.bullet.clipboard", .recap)
        }
        // A track under the two segments: without it the one not chosen read as loose text on the page.
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.inchiostro.opacity(0.07)))
        .frame(maxWidth: 300)
    }

    private func voce(_ nome: String, _ simbolo: String, _ valore: ModoLettore) -> some View {
        let scelta = modo == valore
        return Button { modo = valore } label: {
            HStack(spacing: 7) {
                Image(systemName: simbolo)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(scelta ? Color.vermiglio : Color.inchiostro.opacity(0.55))
                Text(nome.loc)
                    .font(.system(size: 13.5, weight: scelta ? .semibold : .medium))
                    .foregroundStyle(scelta ? Color.inchiostro : Color.inchiostro.opacity(0.68))
                if valore == .recap, haRecap, !scelta {
                    Circle().fill(Color.vermiglio).frame(width: 6, height: 6)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(scelta ? Color.white : .clear)
                .shadow(color: .black.opacity(scelta ? 0.10 : 0), radius: 3, y: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(scelta ? .isSelected : [])
    }
}

/// The recap of a meeting: its points by kind, each with its minute. A click on a point plays that moment.
struct VistaRecap: View {
    let riunione: Riunione
    let testo: TestoRiunione
    let porte: PorteRecap
    /// Plays the audio from this second.
    let ascolta: (TimeInterval) -> Void
    /// The colour of a speaker, from the label written in the transcript.
    let colore: (String) -> Color

    /// What a read of the file is for: another meeting, or a recap that changed on disk.
    private struct Chiave: Equatable {
        let id: UUID
        let giro: Int
    }

    /// The last read, together with what the tab could offer at that moment (it looks at the disk too).
    private struct Letto {
        let chiave: Chiave
        let recap: RecapRiunione?
        let pronto: ProntoRecap
    }

    @State private var letto: Letto?
    @State private var copiato = false
    /// Grows at every copy, so the two seconds of «Copiato» start over.
    @State private var copie = 0

    private var chiave: Chiave { Chiave(id: riunione.id, giro: porte.coordinatore.giro) }

    var body: some View {
        let stato = porte.coordinatore.stato(riunione.id)
        // While the same meeting is read again the old recap stays up; another meeting's never shows.
        let recap = letto?.chiave.id == riunione.id ? letto?.recap : nil

        VStack(alignment: .leading, spacing: 10) {
            lavoro(stato)
            if let recap {
                scheda(recap, inCorso: inCorso(stato))
            } else if stato == .fermo, let letto, letto.chiave == chiave {
                // Only after the read for this key: a recap just written must not flash «no recap».
                nessunRecap(letto.pronto)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: chiave) {
            let questa = chiave
            if letto?.chiave.id != questa.id { copiato = false }
            let recap = await porte.coordinatore.leggi(questa.id)
            guard !Task.isCancelled else { return }
            letto = Letto(chiave: questa, recap: recap, pronto: porte.pronto())
        }
        .task(id: copie) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiato = false
        }
    }

    // MARK: the work

    private func inCorso(_ stato: StatoRecap) -> Bool {
        if case .inCorso = stato { return true }
        return false
    }

    @ViewBuilder private func lavoro(_ stato: StatoRecap) -> some View {
        switch stato {
        case .fermo:
            EmptyView()
        case .inCorso(let parte):
            avanzamento(min(max(parte, 0), 1))
        case .inCoda:
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("In coda: parte appena Staysaid ha finito di registrare e trascrivere.".loc)
                    .foregroundStyle(Color.grigio)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                azione("Annulla") { porte.coordinatore.annulla(riunione.id) }
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 12)
        case .errore(let errore):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Color.grigio).accessibilityHidden(true)
                Text(avviso(errore).loc)
                    .foregroundStyle(Color.grigio)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                azione("Riprova") { porte.coordinatore.chiedi(riunione.id) }
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 12)
        }
    }

    private func avanzamento(_ parte: Double) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                // A short meeting is read in one go: a percentage stuck at zero would say nothing.
                Text(parte > 0 ? "Sto scrivendo il recap… %d%%".loc(Int(parte * 100)) : "Sto leggendo la riunione…".loc)
                    .font(.system(size: 13.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.inchiostro)
                Capsule()
                    .fill(Color.vermiglio.opacity(0.15))
                    .frame(height: 4)
                    .overlay {
                        GeometryReader { spazio in
                            Capsule().fill(Color.vermiglio).frame(width: spazio.size.width * max(parte, 0.04))
                        }
                    }
                    .accessibilityHidden(true)
                Text("Il modello lavora su questo Mac. Per un'ora di riunione servono alcuni minuti: intanto puoi fare altro.".loc)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.grigio)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            azione("Annulla") { porte.coordinatore.annulla(riunione.id) }
        }
        .scheda(margine: 16)
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private func avviso(_ errore: ErroreRecap) -> String {
        switch errore {
        case .modelloAssente: "Il modello del recap non è su questo Mac. Scaricalo dalle Impostazioni."
        case .motoreAssente: "Questa copia di Staysaid non ha il motore del recap."
        case .senzaTesto: "In questa riunione non c'è niente da riassumere."
        case .tempoScaduto: "Il modello ci ha messo troppo. Riprova."
        case .nonParte, .rifiutata, .annullato, .illeggibile: "Il recap non è riuscito. Riprova."
        }
    }

    /// A text command, like the one in the notices of the reader.
    private func azione(_ nome: String, _ fai: @escaping () -> Void) -> some View {
        Button(nome.loc, action: fai)
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Color.vermiglio)
            .fixedSize()
            .accessibilityLabel(nome.loc)
    }

    // MARK: the recap

    private func scheda(_ recap: RecapRiunione, inCorso: Bool) -> some View {
        let tipi = Scelte.recapTipi
        // What came out of the meeting first, the discussion after.
        let sezioni = [PuntoRecap.Tipo.punto, .decisione, .compito, .domanda].filter { tipo in
            tipi.contains(tipo) && recap.punti.contains { $0.tipo == tipo }
        }
        // A summary that was saved is always shown: the Settings choice decides whether the model on this Mac writes one,
        // and what is copied or exported must be what is on screen.
        let riassunto = recap.riassunto?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // An empty transcript is one not read yet, not one that changed.
        let superato = !testo.righe.isEmpty && recap.impronta != RecapRiunione.impronta(di: testo)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                testa(recap)
                if superato {
                    HStack(spacing: 8) {
                        Image(systemName: "text.word.spacing").foregroundStyle(Color.grigio).accessibilityHidden(true)
                        Text("Il testo è cambiato dopo questo recap.".loc).foregroundStyle(Color.grigio)
                    }
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 2)
                }
                if !riassunto.isEmpty { inBreve(riassunto) }
                ForEach(sezioni, id: \.self) { tipo in
                    sezione(tipo, recap.punti.filter { $0.tipo == tipo }.sorted { $0.secondi < $1.secondi })
                }
                if sezioni.isEmpty && riassunto.isEmpty {
                    Text("Niente da segnare in questa riunione.".loc)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.grigio)
                        .padding(.top, 6)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 28)
            // Room for the shadows of the cards, which a scroll view would cut.
            .padding(.horizontal, 12)
            // Dimmed and off while it is being rewritten; on the content, so it still scrolls.
            .opacity(inCorso ? 0.5 : 1)
            .disabled(inCorso)
        }
        .scrollIndicators(.never)
        // Another meeting starts from the top.
        .id(riunione.id)
    }

    /// Who wrote it, and what can be done with the whole recap.
    private func testa(_ recap: RecapRiunione) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(firma(recap.autore))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.grigio)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            comando(copiato ? "Copiato" : "Copia", copiato ? "checkmark" : "doc.on.doc") { copia(recap) }
            // With the recap off nothing may start the engine, even where a saved recap still shows.
            if Scelte.recap && letto?.pronto == .mac {
                comando("Rifai", "arrow.clockwise") { porte.coordinatore.chiedi(riunione.id) }
            }
        }
        .padding(.horizontal, 2)
    }

    /// A small command with its symbol, in a pill: the two things one does with a whole recap.
    private func comando(_ nome: String, _ simbolo: String, _ fai: @escaping () -> Void) -> some View {
        Button(action: fai) {
            HStack(spacing: 5) {
                Image(systemName: simbolo).font(.system(size: 10.5, weight: .semibold))
                Text(nome.loc).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color.inchiostro)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(Color.white))
            .overlay(Capsule().strokeBorder(Color.filo))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(nome.loc)
    }

    private func firma(_ autore: RecapRiunione.Autore) -> String {
        switch autore {
        case .mac(let modello):
            "Scritto da %@ su questo Mac. È una bozza: controlla i punti che contano.".loc(modello)
        case .assistente(let nome):
            if let nome, !nome.isEmpty { "Scritto da %@.".loc(nome) } else { "Scritto dal tuo assistente.".loc }
        case .servizio(let nome, _):
            "Scritto da %@.".loc(nome)
        }
    }

    private func copia(_ recap: RecapRiunione) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(recap.comeTesto(titoli: .locali, tipi: Scelte.recapTipi, nome: { $0.nomeMostrato }),
                                       forType: .string)
        copiato = true
        copie += 1
    }

    /// The few sentences on top, in the largest text of the recap: it is what gets read first.
    private func inBreve(_ riassunto: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("In breve".loc)
                .textCase(.uppercase)
                .tracking(0.7)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(Color.vermiglio)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: riassunto)
                .font(.system(size: 15))
                .lineSpacing(5)
                .foregroundStyle(Color.inchiostro)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .scheda(margine: 16)
    }

    /// The symbol and the colour of a kind of point. The colours are the ones speakers already have in the app.
    private static func aspetto(_ tipo: PuntoRecap.Tipo) -> (simbolo: String, tinta: Color) {
        switch tipo {
        case .decisione: ("checkmark.seal.fill", Color(.sRGB, red: 0x2F / 255, green: 0x6B / 255, blue: 0x5E / 255))
        case .compito: ("checklist", Color.vermiglio)
        case .domanda: ("questionmark", Color(.sRGB, red: 0xB0 / 255, green: 0x7A / 255, blue: 0x1E / 255))
        case .punto: ("text.alignleft", Color(.sRGB, red: 0x3F / 255, green: 0x62 / 255, blue: 0x70 / 255))
        }
    }

    /// One kind of point in a card of its own: a coloured mark, the title, how many, then a line per point.
    private func sezione(_ tipo: PuntoRecap.Tipo, _ punti: [PuntoRecap]) -> some View {
        let titoli = TitoliRecap.locali
        let titolo = switch tipo {
        case .decisione: titoli.decisioni
        case .compito: titoli.compiti
        case .domanda: titoli.domande
        case .punto: titoli.punti
        }
        let aspetto = Self.aspetto(tipo)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: aspetto.simbolo)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(aspetto.tinta)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(aspetto.tinta.opacity(0.14)))
                    .accessibilityHidden(true)
                Text(verbatim: titolo).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.inchiostro)
                Text(verbatim: "\(punti.count)")
                    .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Color.grigio)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 7)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(Array(punti.enumerated()), id: \.element.id) { n, punto in
                if n > 0 { Rectangle().fill(Color.filo).frame(height: 1).padding(.leading, 14) }
                RigaPunto(minuto: Self.minuto(punto.secondi), frase: frase(punto),
                          ascolta: { ascolta(punto.secondi) },
                          togli: {
                              let id = riunione.id
                              Task { await porte.coordinatore.togli(punto: punto.id, da: id) }
                          })
            }
        }
        .padding(.bottom, 5)
        .scheda(margine: 0)
    }

    /// The text of a point, with the owner of a task in front and the doubt at the end.
    private func frase(_ punto: PuntoRecap) -> AttributedString {
        var frase = AttributedString()
        if punto.tipo == .compito, let chi = punto.chi, !chi.isEmpty {
            var nome = AttributedString(chi.nomeMostrato + "  ")
            nome.font = Font.system(size: 14, weight: .bold)
            nome.foregroundColor = colore(chi)
            frase += nome
        }
        frase += AttributedString(punto.testo)
        if punto.daControllare == true {
            // Non-breaking spaces: the note goes to the next line whole, never split in two.
            var nota = AttributedString("\u{00A0}\u{00A0}" + "da controllare".loc.replacingOccurrences(of: " ", with: "\u{00A0}"))
            nota.font = Font.system(size: 11.5, weight: .medium)
            nota.foregroundColor = Color.grigio
            frase += nota
        }
        return frase
    }

    /// `mm:ss`, or `h:mm:ss` from one hour up. The cap keeps a damaged file from overflowing the conversion.
    private static func minuto(_ secondi: TimeInterval) -> String {
        let s = Int(min(max(0, secondi), 1_000_000_000))
        return s < 3600 ? String(format: "%02d:%02d", s / 60, s % 60) : String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    // MARK: no recap

    private func nessunRecap(_ pronto: ProntoRecap) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "checklist")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.vermiglio)
                .frame(width: 56, height: 56)
                .background(Circle().fill(Color.vermiglio.opacity(0.1)))
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            switch pronto {
            case .mac:
                titolo("Nessun recap, per ora")
                riga("Un riassunto, i punti chiave, le decisioni e le cose da fare, ognuno con il suo minuto. Lo scrive un modello su questo Mac: niente esce da qui.")
                Button("Scrivi il recap".loc) { porte.coordinatore.chiedi(riunione.id) }
                    .buttonStyle(PulsantePieno())
                    .accessibilityLabel("Scrivi il recap".loc)
                    .padding(.top, 10)
            case .senzaModello:
                riga("Il modello del recap non è ancora su questo Mac.")
                Button("Apri le Impostazioni".loc) { porte.apriImpostazioni() }
                    .buttonStyle(PulsantePieno())
                    .padding(.top, 10)
            case .senzaMotore:
                riga("Questa copia di Staysaid non ha il motore del recap.")
            case .assistente:
                titolo("Nessun recap, per ora")
                riga("Chiedilo al tuo assistente: «Fai il recap di questa riunione e salvalo in Staysaid».")
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func titolo(_ testo: String) -> some View {
        Text(testo.loc).font(Caratteri.titolo(20)).foregroundStyle(Color.inchiostro).multilineTextAlignment(.center)
    }

    private func riga(_ testo: String) -> some View {
        Text(testo.loc)
            .font(.system(size: 13.5))
            .foregroundStyle(Color.grigio)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One point: its minute, its text, and on hover the ✕ that removes it.
private struct RigaPunto: View {
    let minuto: String
    let frase: AttributedString
    let ascolta: () -> Void
    let togli: () -> Void

    @State private var sopra = false
    @Environment(\.isEnabled) private var attiva

    var body: some View {
        let accesa = sopra && attiva
        Button(action: ascolta) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                // The minute as a small play button: it says what a click on the row does.
                HStack(spacing: 4) {
                    Image(systemName: "play.fill").font(.system(size: 7))
                    Text(verbatim: minuto).font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                }
                .foregroundStyle(accesa ? Color.vermiglio : Color.grigio)
                .padding(.horizontal, 8)
                .frame(minWidth: 62, minHeight: 22)
                .background(Capsule().fill(accesa ? Color.vermiglio.opacity(0.12) : Color.inchiostro.opacity(0.055)))
                Text(frase)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.inchiostro)
                    .lineSpacing(3.5)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 14)
            // Room for the ✕, always: the text must not move under the pointer.
            .padding(.trailing, 36)
            .padding(.vertical, 9)
            .background(Color.inchiostro.opacity(accesa ? 0.03 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(attiva ? .link : nil)
        .accessibilityHint("Ascolta da qui".loc)
        // The ✕ only exists under the pointer: VoiceOver gets the same command from the row.
        .accessibilityAction(named: Text("Togli questo punto".loc), togli)
        .overlay(alignment: .trailing) {
            if accesa {
                Button(action: togli) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.grigio)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Togli questo punto".loc)
                .accessibilityLabel("Togli questo punto".loc)
                .padding(.trailing, 9)
            }
        }
        .onHover { sopra = $0 }
    }
}

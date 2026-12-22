import AppKit
import SwiftUI
import VoceCore

/// Il pannello che si apre dalla barra dei menu, nello stile della finestra.
struct PannelloMenu: View {
    let coordinatore: Coordinatore
    let riunioni: CoordinatoreRiunioni?
    let trascrizione: TrascrizioneRiunioni?
    /// Apre la finestra; con un nome, su quella sezione.
    let apri: (String?) -> Void
    /// Da chiamare dopo il cambio di una scelta sulla dettatura.
    var applica: () -> Void = {}
    @State private var copiata: UUID?
    @State private var microfoni: [Microfono] = []
    @State private var microfono = ""
    @State private var lingua = "auto"

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                IconaVoce(lato: 20)
                Text(verbatim: "Staysaid").font(Caratteri.titolo(15.5, peso: 750))
                Spacer()
                iconaInAlto("macwindow", "Apri Staysaid") { chiudi(); apri(nil) }
                iconaInAlto("gearshape", "Impostazioni") { chiudi(); apri("impostazioni") }
            }

            strisciaDettatura

            if let riunioni, let riunione = riunioni.stato.riunioneInCorso {
                inCorso(riunione, riunioni)
            }
            pulsanteRiunione

            if trascrizione?.inCorso != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Trascrivo una riunione…").font(.system(size: 12.5)).foregroundStyle(Color.grigio)
                    BarraLavoro()
                }
            }

            ultime
            scelteRapide

            HStack {
                Text("Tasto destro sull'icona per il menu").font(.system(size: 10.5)).foregroundStyle(Color.grigio)
                Spacer()
                Button("Esci") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .padding(.horizontal, 4)
        }
        .padding(11)
        .frame(width: 292)
        .foregroundStyle(Color.inchiostro)
        .background(Color.carta)
        .environment(\.colorScheme, .light)
        .tint(.vermiglio)
        .task { await coordinatore.ricarica() }
        .onAppear {
            microfoni = Microfoni.elenco()
            microfono = Scelte.microfono ?? ""
            lingua = Scelte.codiceLingua
        }
    }

    private func iconaInAlto(_ simbolo: String, _ nome: String, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Image(systemName: simbolo)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.inchiostro.opacity(0.07)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(nome.loc)
        .accessibilityLabel(nome.loc)
    }

    /// La dettatura in una striscia scura: stato, tasto, e un clic per avviarla o fermarla.
    /// Scrive nell'app davanti: il pannello si chiude prima e le rida' il fuoco.
    private var strisciaDettatura: some View {
        let stato: (testo: String, acceso: Bool, registra: Bool) = switch coordinatore.stato {
        case .ferma: ("Pronta", false, false)
        case .registra: ("Ti ascolto", true, true)
        case .trascrive: ("Trascrivo…", true, false)
        case .errore: ("Qualcosa non va", true, false)
        }
        return Button {
            chiudi()
            coordinatore.tocco()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: stato.registra ? "stop.fill" : "mic.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.inchiostro)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(stato.acceso ? Color.brace : Color.carta))
                VStack(alignment: .leading, spacing: 1) {
                    Text(stato.testo.loc).font(.system(size: 12.5, weight: .bold)).foregroundStyle(Color.carta)
                    Text((stato.registra ? "Clic per finire" : "Clic per dettare").loc)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.carta.opacity(0.72))
                }
                Spacer(minLength: 6)
                if !stato.registra { Tasto(nome: Scelte.tasto.nome, scuro: true, piccolo: true) }
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.inchiostro))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((stato.registra ? "Ferma dettatura" : "Avvia dettatura").loc)
    }

    /// Le due scelte che si cambiano piu' spesso, senza aprire le Impostazioni.
    private var scelteRapide: some View {
        VStack(spacing: 0) {
            sceltaRapida("mic", "Microfono", valore: microfoni.first { $0.id == microfono }?.nome ?? "Quello di sistema".loc) {
                Button("Quello di sistema") { cambiaMicrofono("") }
                Divider()
                ForEach(microfoni) { m in Button(m.nome) { cambiaMicrofono(m.id) } }
            }
            Rectangle().fill(Color.filo).frame(height: 1).padding(.leading, 36)
            sceltaRapida("globe", "Lingua", valore: Scelte.lingue.first { $0.codice == lingua }?.nome ?? "Automatica".loc) {
                Button("Automatica") { cambiaLingua("auto") }
                Divider()
                ForEach(Scelte.lingue, id: \.codice) { l in Button(l.nome) { cambiaLingua(l.codice) } }
            }
        }
        .scheda(margine: 0)
    }

    private func sceltaRapida<Voci: View>(_ simbolo: String, _ nome: String, valore: String,
                                          @ViewBuilder voci: () -> Voci) -> some View {
        Menu {
            voci()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: simbolo).font(.system(size: 12, weight: .medium)).frame(width: 18).foregroundStyle(Color.grigio)
                Text(nome.loc).font(.system(size: 12))
                Spacer(minLength: 8)
                Text(verbatim: valore).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.grigio)
            }
            .padding(.horizontal, 10)
            .frame(height: 29)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    private func cambiaMicrofono(_ id: String) {
        microfono = id
        Scelte.microfono = id.isEmpty ? nil : id
        applica()
    }

    private func cambiaLingua(_ codice: String) {
        lingua = codice
        Scelte.codiceLingua = codice
        applica()
    }

    /// Riunione che si sta registrando: tempo, muto e il comando per fermarla.
    private func inCorso(_ riunione: Riunione, _ riunioni: CoordinatoreRiunioni) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                LogoVoce().fill(Color.vermiglio).frame(width: 11, height: 15)
                Text("Registro la riunione").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(riunione.inizio, style: .timer).monospacedDigit().font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Text(testoMuto(riunioni.inMuto)).font(.system(size: 12.5)).foregroundStyle(.secondary)
            if riunioni.sospettoMuto {
                Button("Ti sento: registra la mia voce") { riunioni.registraComunque() }
                    .buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.vermiglio)
            }
        }
        .scheda(margine: 12)
    }

    @ViewBuilder private var pulsanteRiunione: some View {
        if let riunioni {
            switch riunioni.stato {
            case .nessuna:
                Button { chiudi(); riunioni.avviaAMano() } label: { etichetta("Registra riunione", punto: true, suPieno: true) }
                    .buttonStyle(PulsantePieno(largo: true, basso: true))
            case .chiede:
                Button { chiudi(); riunioni.rispondi(registra: true) } label: { etichetta("Registra riunione", punto: true) }
                    .buttonStyle(PulsantePieno(largo: true, basso: true))
            case .avvio:
                Button("Avvio…") {}.buttonStyle(PulsantePieno(largo: true, basso: true)).disabled(true).opacity(0.6)
            case .chiude:
                Button("Salvo…") {}.buttonStyle(PulsantePieno(largo: true, basso: true)).disabled(true).opacity(0.6)
            case .registra:
                Button { chiudi(); riunioni.ferma() } label: { etichetta("Ferma e salva", punto: false) }
                    .buttonStyle(PulsantePieno(largo: true, basso: true))
            case .chiedeFine:
                Button { chiudi(); riunioni.rispondiFine(ferma: true) } label: { etichetta("Ferma e salva", punto: false) }
                    .buttonStyle(PulsantePieno(largo: true, basso: true))
            }
        } else {
            Button("Riunioni non disponibili") {}.buttonStyle(PulsantePieno(largo: true, basso: true)).disabled(true).opacity(0.6)
        }
    }

    private func etichetta(_ testo: String, punto: Bool, suPieno: Bool = false) -> some View {
        HStack(spacing: 7) {
            if punto {
                Circle().fill(suPieno ? Color.white : Color.vermiglio).frame(width: 8, height: 8)
            } else {
                RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 8, height: 8)
            }
            Text(testo.loc)
        }
    }

    @ViewBuilder private var ultime: some View {
        let elenco = Array(coordinatore.ultime.prefix(4))
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Ultime dettature").font(.system(size: 11.5, weight: .bold))
                Spacer()
                Text("Clic per copiare").font(.system(size: 11)).foregroundStyle(Color.grigio)
            }
            .padding(.horizontal, 4)
            if elenco.isEmpty {
                Text("Nessuna dettatura. Premi \(Scelte.tasto.nome) per dettare.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .scheda(margine: 12)
            } else {
                VStack(spacing: 0) {
                    ForEach(elenco) { d in
                        RigaUltima(dettatura: d, copiata: copiata == d.id) {
                            guard let testo = d.testo else { return }
                            Coordinatore.copiaNegliAppunti(testo)
                            copiata = d.id
                            Task {
                                try? await Task.sleep(for: .milliseconds(600))
                                chiudi()
                                copiata = nil
                            }
                        }
                        if d.id != elenco.last?.id { Divider().opacity(0.5).padding(.horizontal, 10) }
                    }
                }
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
                .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
            }
        }
    }

    private func testoMuto(_ inMuto: Bool?) -> String {
        switch inMuto {
        case true?: "Sei in muto: la tua voce non viene registrata".loc
        case false?: "Microfono acceso: registro anche te".loc
        case nil: "Registro sempre la tua voce".loc
        }
    }

    /// Chiude il pannello e ridà il fuoco all'app di prima.
    private func chiudi() {
        NSApp.keyWindow?.close()
        NSApp.deactivate()
    }
}

/// Una dettatura recente: un clic la copia.
private struct RigaUltima: View {
    let dettatura: Dettatura
    let copiata: Bool
    let copia: () -> Void
    @State private var sopra = false

    var body: some View {
        Button(action: copia) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(dettatura.data.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.grigio)
                Text(anteprima)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .foregroundStyle(dettatura.testo == nil ? Color.secondary : Color.inchiostro)
                Spacer(minLength: 4)
                if copiata {
                    Label("Copiata", systemImage: "checkmark")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.vermiglio)
                } else if sopra, dettatura.testo != nil {
                    Image(systemName: "doc.on.doc").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(sopra ? Color.carta : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(dettatura.testo == nil)
        .onHover { sopra = $0 }
        .help(dettatura.testo == nil ? "" : "Copia")
    }

    private var anteprima: String {
        guard let testo = dettatura.testo else { return "Non trascritta".loc }
        return testo.replacingOccurrences(of: "\n", with: " ")
    }
}

/// Pulsante bianco con il bordo, per l'azione che non e' la principale.
struct PulsanteChiaro: ButtonStyle {
    var largo = true
    var basso = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: basso ? 12.5 : 14, weight: .semibold))
            .foregroundStyle(Color.inchiostro)
            .padding(.horizontal, 18)
            .frame(maxWidth: largo ? .infinity : nil)
            .frame(height: basso ? 30 : 38)
            .background(Capsule()
                .fill(Color.white.opacity(configuration.isPressed ? 0.7 : 1)))
            .overlay(Capsule().strokeBorder(Color.inchiostro.opacity(0.14)))
            .contentShape(Capsule())
    }
}

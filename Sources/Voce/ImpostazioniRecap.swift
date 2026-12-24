import SwiftUI
import VoceCore

/// Settings › Recap: on or off, who writes it, which model, when it starts and what it contains.
struct ImpostazioniRecap: View {
    let modelli: [ModelloLocaleRecap]
    /// One download per model, by model id.
    let scarichi: [String: ScaricoRecap]
    /// Memory of this Mac, in GB.
    let ramGB: Int
    /// False in a build made without the engine.
    let motorePresente: Bool

    @State private var acceso = Scelte.recap
    @State private var autore = Scelte.recapAutore
    @State private var modelloScelto = Scelte.recapModello
    @State private var dopoRiunione = Scelte.recapDopoRiunione
    @State private var tipi = Scelte.recapTipi
    @State private var riassunto = Scelte.recapRiassunto

    @Environment(PorteRecap.self) private var porte: PorteRecap?

    var body: some View {
        // A page of its own: three groups, like the other pages of Settings.
        VStack(spacing: 12) {
            Gruppo(titolo: "Recap delle riunioni") {
                Riga(nome: "Scrivi il recap delle riunioni") { interruttore("Scrivi il recap delle riunioni", $acceso) }
                Nota(testo: "Un riassunto, i punti chiave, le decisioni, le cose da fare e le domande aperte di una riunione, ognuno con il suo minuto. Finché è spento Staysaid non scarica e non avvia niente.")
            }
            if acceso {
                Gruppo(titolo: "Chi lo scrive") { chiLoScrive }
                Gruppo(titolo: "Cosa contiene") { contenuto }
            }
        }
        .onChange(of: acceso) {
            Scelte.recap = acceso
            // Stopped, not removed: what is on disk stays. A recap queued or being written stops too: off means nothing runs.
            if !acceso {
                scarichi.values.forEach { $0.ferma() }
                Task { await porte?.coordinatore.chiudi() }
            }
        }
        .onChange(of: autore) {
            Scelte.recapAutore = autore
            // With an assistant writing, nothing runs on this Mac: a recap queued here would overwrite the assistant's.
            if autore == .assistente { Task { await porte?.coordinatore.chiudi() } }
        }
        .onChange(of: modelloScelto) { Scelte.recapModello = modelloScelto }
        .onChange(of: dopoRiunione) { Scelte.recapDopoRiunione = dopoRiunione }
        .onChange(of: tipi) { Scelte.recapTipi = tipi }
        .onChange(of: riassunto) { Scelte.recapRiassunto = riassunto }
    }

    @ViewBuilder private var chiLoScrive: some View {
        Riga(nome: "Il recap lo scrive") {
            Picker("Il recap lo scrive".loc, selection: $autore) {
                Text("Questo Mac".loc).tag(AutoreScelto.mac)
                Text("Un assistente collegato".loc).tag(AutoreScelto.assistente)
            }
            .labelsHidden().fixedSize()
        }
        switch autore {
        case .mac:
            if !motorePresente {
                Nota(testo: "Questa copia di Staysaid non ha il motore del recap.", colore: .vermiglio)
            }
            ForEach(modelli) { modello in
                if let scarico = scarichi[modello.id] {
                    rigaModello(modello, scarico)
                }
            }
            Nota(testo: "Il modello gira su questo Mac e solo mentre scrive un recap: poi esce e ridà la memoria. Il testo delle riunioni non esce dal Mac.")
            Riga(nome: "Quando") {
                Picker("Quando".loc, selection: $dopoRiunione) {
                    Text("A richiesta".loc).tag(false)
                    Text("Dopo ogni riunione".loc).tag(true)
                }
                .labelsHidden().fixedSize()
            }
        case .assistente:
            Nota(testo: "Chiedi al tuo assistente il recap di una riunione: lo salva qui, accanto al testo. Il testo passa dal servizio dell'assistente. Si collega dalla scheda Assistenti.")
        }
    }

    @ViewBuilder private var contenuto: some View {
        Riga(nome: "Riassunto in cima") { interruttore("Riassunto in cima", $riassunto) }
        Nota(testo: "Poche frasi sopra i punti. È la parte più libera: va riletta.")
        Divider().opacity(0.5)
        Riga(nome: "Punti chiave") { tipo("Punti chiave", .punto) }
        Riga(nome: "Decisioni") { tipo("Decisioni", .decisione) }
        Riga(nome: "Cose da fare") { tipo("Cose da fare", .compito) }
        Riga(nome: "Domande aperte") { tipo("Domande aperte", .domanda) }
    }

    /// The switch at the end of a row: the row already shows the name, the label stays for VoiceOver.
    private func interruttore(_ nome: String, _ valore: Binding<Bool>) -> some View {
        Toggle(nome.loc, isOn: valore)
            .labelsHidden()
            .toggleStyle(.switch)
    }

    private func tipo(_ nome: String, _ tipo: PuntoRecap.Tipo) -> some View {
        Toggle(nome.loc, isOn: Binding(
            get: { tipi.contains(tipo) },
            set: { si in
                if si { tipi.insert(tipo) } else { tipi.remove(tipo) }
            }))
            .labelsHidden()
            .toggleStyle(.switch)
    }

    /// Picking a model and downloading it are two things: the row picks, only the button downloads.
    private func rigaModello(_ modello: ModelloLocaleRecap, _ scarico: ScaricoRecap) -> some View {
        let proposto = ModelliRecap.proposto(ramGB: ramGB)
        let scelto = modello.id == (modelloScelto ?? proposto)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    modelloScelto = modello.id
                } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: scelto ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(scelto ? Color.vermiglio : Color.grigio)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Text(verbatim: modello.nome)
                                if modello.id == proposto {
                                    Text("consigliato per questo Mac".loc)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Color.grigio)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.filo))
                                }
                            }
                            Text(descrizione(modello))
                                .font(.system(size: 13))
                                .lineSpacing(2)
                                .foregroundStyle(Color.grigio)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(scelto ? .isSelected : [])
                comandi(scarico)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if case .errore(let frase) = scarico.stato {
                Nota(testo: frase, colore: .vermiglio)
            }
        }
    }

    @ViewBuilder private func comandi(_ scarico: ScaricoRecap) -> some View {
        switch scarico.stato {
        case .assente:
            Button("Scarica".loc) { scarico.scarica() }
                .disabled(!motorePresente)
        case .inCorso(let frazione):
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verbatim: "%d%%".loc(Int(frazione * 100)))
                        .monospacedDigit()
                    Button("Ferma".loc) { scarico.ferma() }
                }
                ProgressView(value: frazione)
                    .frame(width: 100)
            }
        case .pronto:
            HStack(spacing: 8) {
                Stato(attivo: true, testo: "Sul Mac")
                Button("Elimina".loc) { scarico.cancella() }
            }
        case .errore:
            Button("Riprova".loc) { scarico.scarica() }
                .disabled(!motorePresente)
        }
    }

    private func descrizione(_ modello: ModelloLocaleRecap) -> String {
        let dimensione = ByteCountFormatter.string(fromByteCount: modello.file.byte, countStyle: .file)
        let memoria = modello.memoriaGB.formatted(.number.precision(.fractionLength(1))) + " GB"
        let minuti = max(1, Int((Double(modello.secondiPerOra) / 60).rounded()))
        if modello.id == ModelliRecap.leggero {
            return "Più leggero e più veloce. %@ da scaricare, circa %@ di memoria mentre lavora, circa %d minuti per un'ora di riunione."
                .loc(dimensione, memoria, minuti)
        }
        return "Più grande. %@ da scaricare, circa %@ di memoria mentre lavora, circa %d minuti per un'ora di riunione."
            .loc(dimensione, memoria, minuti)
    }
}

import AVFoundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoceCore

/// Le riunioni: a sinistra l'elenco, a destra quella scelta, da leggere e ascoltare senza cambiare schermata.
struct VistaRiunioni: View {
    let riunioni: CoordinatoreRiunioni?
    let trascrizione: TrascrizioneRiunioni?
    /// Solo per le anteprime.
    var apriPrima = false
    var cerca = ""
    var correggi = false
    var revisione = false

    var body: some View {
        if let riunioni, let trascrizione {
            ColonneRiunioni(riunioni: riunioni, trascrizione: trascrizione, apriPrima: apriPrima, cercaSubito: cerca, correggiSubito: correggi, revisioneSubito: revisione)
        } else {
            Vuoto(titolo: "Riunioni non disponibili", simbolo: "person.2",
                  descrizione: "Staysaid non riesce a usare la cartella delle riunioni in Application Support.")
        }
    }
}

/// Cio' che si puo' fare su una riunione, dal menu della riga e da quello del lettore.
struct AzioniRiunione {
    let riprova: (() -> Void)?
    let rinomina: (String) -> Void
    let mostra: () -> Void
    let elimina: () -> Void
}

private struct ColonneRiunioni: View {
    let riunioni: CoordinatoreRiunioni
    let trascrizione: TrascrizioneRiunioni
    var apriPrima = false
    var cercaSubito = ""
    var correggiSubito = false
    var revisioneSubito = false
    /// Le voci che aspettano un si' o un no, in tutte le riunioni.
    @State private var daConfermare: [VoceDaConfermare] = []
    @State private var revisione = false
    @State private var apertaPrima = false
    /// La riunione aperta nel dettaglio. Nil: si vede l'elenco.
    @State private var scelta: UUID?
    @State private var ricerca = ""
    /// Le battute che contengono il testo cercato, per riunione.
    @State private var trovate: [UUID: TrovataRiunione] = [:]
    @State private var cercatore = RicercaRiunioni()
    /// Il punto da cui aprire il lettore: la battuta scelta tra quelle trovate.
    @State private var apriA: TimeInterval?
    @State private var filtro: Filtro = .tutte
    /// Solo le riunioni con questa persona.
    @State private var persona: String?
    @State private var inCalendario: [(titolo: String, inizio: Date)] = []
    @State private var permessoCalendario = CalendarioRiunioni.permesso

    private enum Filtro: String, CaseIterable, Identifiable {
        case tutte = "Tutte", chiamate = "Chiamate", importate = "Importate", daTrascrivere = "Da trascrivere"
        var id: Self { self }
        var simbolo: String {
            switch self {
            case .tutte: "tray.full"
            case .chiamate: "phone"
            case .importate: "arrow.down"
            case .daTrascrivere: "hourglass"
            }
        }
        func tiene(_ r: Riunione) -> Bool {
            switch self {
            case .tutte: true
            case .chiamate: r.importata != true
            case .importate: r.importata == true
            case .daTrascrivere: r.trascrizione != .fatta
            }
        }
    }

    /// Le persone che compaiono in piu' riunioni, le prime cinque.
    private var persone: [(nome: String, volte: Int)] {
        var conta: [String: Int] = [:]
        for r in riunioni.riunioni { for nome in Set((r.persone ?? [:]).values) { conta[nome, default: 0] += 1 } }
        return conta.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(5).map { ($0.key, $0.value) }
    }

    /// Ore registrate negli ultimi sette giorni.
    private var oreSettimana: String {
        let da = Date().addingTimeInterval(-7 * 24 * 3600)
        let minuti = Int(riunioni.riunioni.filter { $0.inizio >= da }.reduce(0) { $0 + $1.durata } / 60)
        return minuti < 60 ? "\(minuti) min" : "\(minuti / 60) h \(String(format: "%02d", minuti % 60))"
    }
    @State private var daEliminare: Riunione?
    @State private var importa = false
    @State private var importando = false
    @State private var erroreImportazione: String?
    /// Due file senza un nome che dica quale e' il microfono.
    @State private var daAssegnare: Coppia?

    private struct Coppia: Identifiable {
        let a: URL, b: URL
        var id: String { a.path + "\n" + b.path }
    }

    private var inCorso: UUID? { riunioni.stato.riunioneInCorso?.id }

    /// Senza id nello stato (avvio, chiude) si protegge quella ancora aperta sul disco.
    private func attiva(_ r: Riunione) -> Bool { r.id == inCorso || (r.stato == .inCorso && riunioni.stato.haFileAperti) }

    /// Le riunioni per giorno, dal piu' recente.
    private var giorni: [(giorno: Date, riunioni: [Riunione])] {
        let calendario = Calendar.current
        let cerca = ricerca.trimmingCharacters(in: .whitespaces)
        let visibili = riunioni.riunioni.filter { r in
            guard filtro.tiene(r) else { return false }
            if let persona, !(r.persone ?? [:]).values.contains(persona) { return false }
            return cerca.isEmpty || trovate[r.id] != nil || r.titolo.localizedCaseInsensitiveContains(cerca)
                || (r.persone ?? [:]).values.contains { $0.localizedCaseInsensitiveContains(cerca) }
        }
        return Dictionary(grouping: visibili) { calendario.startOfDay(for: $0.inizio) }
            .map { ($0.key, $0.value.sorted { $0.inizio > $1.inizio }) }
            .sorted { $0.0 > $1.0 }
    }

    private var aperta: Riunione? { riunioni.riunioni.first { $0.id == scelta } }

    var body: some View {
        HStack(spacing: 0) {
            colonna
            dettaglio.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Un file audio trascinato sulla finestra si importa come dal pulsante.
        .dropDestination(for: URL.self) { file, _ in
            guard !importando, !file.isEmpty else { return false }
            scegli(file)
            return true
        }
        .fileImporter(isPresented: $importa, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { esito in
            guard case .success(let scelti) = esito, !scelti.isEmpty else { return }
            scegli(scelti)
        }
        .confirmationDialog("Quale dei due file è il tuo microfono?",
                            isPresented: Binding(get: { daAssegnare != nil }, set: { aperto in if !aperto { daAssegnare = nil } }),
                            titleVisibility: .visible,
                            presenting: daAssegnare) { coppia in
            Button(coppia.a.lastPathComponent) { avvia(ImportaRiunione.Tracce(microfono: coppia.a, sistema: coppia.b)) }
            Button(coppia.b.lastPathComponent) { avvia(ImportaRiunione.Tracce(microfono: coppia.b, sistema: coppia.a)) }
            Button("Annulla", role: .cancel) {}
        } message: { _ in
            Text("L'altro è l'audio delle persone in chiamata.")
        }
        .confirmationDialog("Sposto la riunione nel Cestino?",
                            isPresented: Binding(get: { daEliminare != nil }, set: { aperto in if !aperto { daEliminare = nil } }),
                            titleVisibility: .visible,
                            presenting: daEliminare) { r in
            Button("Sposta nel Cestino", role: .destructive) {
                Task { await riunioni.elimina(r.id) }
            }
            Button("Annulla", role: .cancel) {}
        }
        // Si ricarica all'apertura e a ogni cambio di stato, non a giro.
        .task(id: riunioni.stato) {
            await riunioni.ricarica()
            // Eliminata mentre era aperta: si torna all'elenco.
            if aperta == nil { scelta = nil }
            if !cercaSubito.isEmpty, ricerca.isEmpty { ricerca = cercaSubito }
            if apriPrima, !apertaPrima { apertaPrima = true; scelta = riunioni.riunioni.max { $0.inizio < $1.inizio }?.id }
            inCalendario = CalendarioRiunioni.oggi()
        }
        // Un nome dato, una trascrizione finita o le impronte appena calcolate cambiano cio' che c'e' da confermare.
        .task(id: riunioni.riunioni.map { "\($0.id)|\($0.trascrizione)|\(($0.persone ?? [:]).sorted { $0.key < $1.key })" }) {
            await aggiornaVoci()
            if revisioneSubito, !apertaPrima { apertaPrima = true; revisione = true }
        }
    }

    // MARK: colonna

    /// La colonna guida: registrare, importare, cercare. L'elenco sta a destra, in grande.
    private var colonna: some View {
        Colonna(titolo: "Riunioni") {
            VStack(alignment: .leading, spacing: 8) {
                pulsanteRegistra
                Button { importa = true } label: {
                    HStack(spacing: 7) { Image(systemName: "arrow.down").font(.system(size: 11, weight: .bold)); Text("Importa audio…") }
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PulsanteCapsula(pieno: false))
                .disabled(importando)
                .help("Una riunione registrata con un'altra app: un file solo, oppure microfono e audio degli altri")
            }
            .padding(.horizontal, 16)

            if importando || erroreImportazione != nil {
                HStack(spacing: 8) {
                    if importando {
                        ProgressView().controlSize(.small)
                        Text("Importo l'audio…").foregroundStyle(Color.grigio)
                    }
                    if let erroreImportazione {
                        Text(erroreImportazione.loc).foregroundStyle(Color.vermiglio).lineLimit(3)
                    }
                }
                .font(.system(size: 12))
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    TitolettoColonna(testo: "Mostra")
                    ForEach(Filtro.allCases) { f in
                        RigaColonna(nome: f.rawValue.loc, valore: "\(riunioni.riunioni.filter(f.tiene).count)", simbolo: f.simbolo,
                                    scelta: filtro == f && persona == nil && !revisione) { filtro = f; persona = nil; scelta = nil; revisione = false }
                    }

                    if !daConfermare.isEmpty || revisione {
                        TitolettoColonna(testo: "Voci")
                        RigaColonna(nome: "Da confermare".loc, valore: "\(daConfermare.count)", simbolo: "person.wave.2", scelta: revisione) {
                            revisione = true; persona = nil; scelta = nil
                        }
                    }

                    TitolettoColonna(testo: "Oggi in calendario")
                    if permessoCalendario != .fullAccess {
                        Button {
                            Task { await CalendarioRiunioni.chiedi(); permessoCalendario = CalendarioRiunioni.permesso; inCalendario = CalendarioRiunioni.oggi() }
                        } label: {
                            Text("Mostra qui le riunioni di oggi").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.vermiglio)
                                .padding(.horizontal, 16).frame(height: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else if inCalendario.isEmpty {
                        Text("Nessun'altra riunione oggi.").font(.system(size: 12.5)).foregroundStyle(Color.grigio)
                            .padding(.horizontal, 16).frame(height: 28)
                    } else {
                        ForEach(Array(inCalendario.prefix(4).enumerated()), id: \.offset) { _, evento in
                            RigaColonna(nome: evento.titolo, valore: evento.inizio.formatted(.dateTime.hour().minute()), simbolo: "calendar")
                        }
                    }

                    if !persone.isEmpty {
                        TitolettoColonna(testo: "Persone")
                        ForEach(persone, id: \.nome) { p in
                            RigaColonna(nome: p.nome, valore: "\(p.volte)", simbolo: "person", scelta: persona == p.nome && !revisione) {
                                persona = persona == p.nome ? nil : p.nome
                                filtro = .tutte; scelta = nil; revisione = false
                            }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            Text("%d riunioni · %@ in 7 giorni · %@".loc(riunioni.riunioni.count, oreSettimana, riunioni.spazio.formatted(.byteCount(style: .file))))
                .font(.system(size: 11))
                .foregroundStyle(Color.grigio)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
        }
    }

    /// L'elenco delle riunioni, per giorno: un clic apre la riunione.
    private var elenco: some View {
        VStack(spacing: 10) {
            HStack {
                Text(verbatim: persona ?? filtro.rawValue.loc).font(.system(size: 13)).foregroundStyle(Color.grigio)
                Spacer()
                CampoRicerca(testo: $ricerca, invito: "Cerca nelle riunioni").frame(width: 240)
            }
            .padding(.horizontal, 24)
            if riunioni.riunioni.isEmpty {
                Vuoto(titolo: "Nessuna riunione", simbolo: "person.2",
                      descrizione: "Quando inizia una chiamata, Staysaid ti chiede se registrarla. Oppure trascina qui un file audio.")
            } else if giorni.isEmpty {
                Vuoto(titolo: "Nessun risultato", simbolo: "magnifyingglass",
                      descrizione: ricerca.isEmpty ? "Nessuna riunione in questo elenco." : "Nessuna riunione contiene «%@».".loc(ricerca))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(giorni, id: \.giorno) { gruppo in
                            Text(Self.nome(giorno: gruppo.giorno))
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 4)
                                .padding(.top, 8)
                            ForEach(gruppo.riunioni) { r in
                                VoceElenco(riunione: r, attiva: attiva(r), lavora: trascrizione.inCorso == r.id,
                                           riunioni: riunioni, azioni: azioni(r)) { apriA = nil; scelta = r.id }
                                if let trovata = trovate[r.id] {
                                    BraniTrovati(trovata: trovata, cercato: ricerca.trimmingCharacters(in: .whitespaces)) { tempo in
                                        apriA = tempo; scelta = r.id
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 28)
                }
                .scrollIndicators(.never)
                .sfumaBordi()
            }
        }
        .padding(.top, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Si cerca dentro i testi poco dopo l'ultimo tasto, non a ogni lettera.
        .task(id: ricerca) {
            let cerca = ricerca.trimmingCharacters(in: .whitespaces)
            guard cerca.count >= 2 else { trovate = [:]; return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            let esito = await cercatore.cerca(cerca, in: riunioni.riunioni.filter { $0.trascrizione == .fatta })
            if !Task.isCancelled { trovate = esito }
        }
    }

    private static func nome(giorno: Date) -> String {
        let calendario = Calendar.current
        if calendario.isDateInToday(giorno) { return "Oggi".loc }
        if calendario.isDateInYesterday(giorno) { return "Ieri".loc }
        let stessoAnno = calendario.component(.year, from: giorno) == calendario.component(.year, from: Date())
        return giorno.formatted(stessoAnno ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    private func azioni(_ r: Riunione) -> AzioniRiunione {
        let riprovabile = !attiva(r) && trascrizione.inCorso == nil && r.stato != .inCorso
        return AzioniRiunione(riprova: riprovabile ? { trascrizione.riprova(r.id) } : nil,
                              rinomina: { nome in Task { await trascrizione.rinomina(r.id, nome: nome) } },
                              mostra: { mostraNelFinder(r.id) },
                              elimina: { daEliminare = r })
    }

    /// Registra, oppure ferma quella in corso: gli stessi comandi del menu.
    @ViewBuilder private var pulsanteRegistra: some View {
        switch riunioni.stato {
        case .registra, .chiedeFine:
            Button {
                if case .chiedeFine = riunioni.stato { riunioni.rispondiFine(ferma: true) } else { riunioni.ferma() }
            } label: {
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 8, height: 8)
                    Text("Ferma e salva")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PulsanteCapsula())
        case .avvio:
            Button {} label: { Text("Avvio…").frame(maxWidth: .infinity) }.buttonStyle(PulsanteCapsula()).disabled(true).opacity(0.6)
        case .chiude:
            Button {} label: { Text("Salvo…").frame(maxWidth: .infinity) }.buttonStyle(PulsanteCapsula()).disabled(true).opacity(0.6)
        case .chiede:
            Button { riunioni.rispondi(registra: true) } label: { etichettaRegistra }
                .buttonStyle(PulsanteCapsula())
        default:
            Button { riunioni.avviaAMano() } label: { etichettaRegistra }
                .buttonStyle(PulsanteCapsula())
        }
    }

    private var etichettaRegistra: some View {
        HStack(spacing: 7) {
            Circle().fill(.white).frame(width: 8, height: 8)
            Text("Registra riunione")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: dettaglio

    @ViewBuilder private var dettaglio: some View {
        if let r = aperta {
            let fatta = r.trascrizione == .fatta && r.testo.map { FileManager.default.fileExists(atPath: $0) } == true
            if fatta, !attiva(r), trascrizione.inCorso != r.id {
                LettoreRiunione(riunione: r, riunioni: riunioni, trascrizione: trascrizione, azioni: azioni(r), apriA: apriA, correggiSubito: correggiSubito) { scelta = nil }
            } else {
                AttesaRiunione(riunione: r, attiva: attiva(r), lavora: trascrizione.inCorso == r.id, azioni: azioni(r)) { scelta = nil }
            }
        } else if revisione {
            RevisioneVoci(voci: daConfermare, riunioni: riunioni.riunioni, audio: { await riunioni.audio(per: $0) },
                          apri: { voce in apriA = voce.tempo; scelta = voce.riunione },
                          conferma: { voci in
                              Task {
                                  for voce in voci { await trascrizione.confermaVoce(voce.riunione, numero: voce.proposta.numero, nome: voce.proposta.nome) }
                                  await aggiornaVoci()
                              }
                          },
                          rifiuta: { voce in
                              Task {
                                  await trascrizione.rifiutaVoce(voce.riunione, numero: voce.proposta.numero, nome: voce.proposta.nome)
                                  await aggiornaVoci()
                              }
                          })
        } else {
            elenco
        }
    }

    private func aggiornaVoci() async {
        let nuove = await trascrizione.vociDaConfermare()
        withAnimation(.easeOut(duration: 0.2)) { daConfermare = nuove }
    }

    private func scegli(_ scelti: [URL]) {
        erroreImportazione = nil
        do {
            switch try ImportaRiunione.scegli(scelti) {
            case .pronta(let tracce): avvia(tracce)
            case .daChiedere(let a, let b): daAssegnare = Coppia(a: a, b: b)
            }
        } catch {
            erroreImportazione = (error as? ErroreImportazione)?.messaggio ?? "Importazione non riuscita"
        }
    }

    private func avvia(_ tracce: ImportaRiunione.Tracce) {
        importando = true
        erroreImportazione = nil
        Task {
            do {
                try await riunioni.importa(tracce)
                trascrizione.controlla()
            } catch {
                erroreImportazione = (error as? ErroreImportazione)?.messaggio ?? "Importazione non riuscita"
            }
            importando = false
        }
    }

    private func mostraNelFinder(_ id: UUID) {
        Task {
            let cartella = await riunioni.cartella(per: id)
            NSWorkspace.shared.activateFileViewerSelecting([cartella])
        }
    }
}

extension Riunione {
    /// «25 min», «1 h 05 min», «40 s».
    var durataBreve: String {
        let minuti = Int((durata / 60).rounded())
        if durata < 60 { return "\(Int(durata)) s" }
        if minuti < 60 { return "\(minuti) min" }
        return "\(minuti / 60) h \(String(format: "%02d", minuti % 60)) min"
    }

    /// Lo stato in una parola, quando la trascrizione non e' pronta. Nil se e' pronta.
    func statoBreve(attiva: Bool, lavora: Bool) -> String? {
        if attiva { return "In corso" }
        if lavora { return "Trascrivo…" }
        let stato = trascrizione ?? .daFare
        if self.stato == .interrotta, stato != .fatta { return "Interrotta" }
        switch stato {
        case .daFare, .inCorso: return durata < 3 ? "Troppo breve" : "In attesa"
        case .fatta: return nil
        case .fallita: return "Non riuscita"
        }
    }
}

/// Torna all'elenco delle riunioni. Anche con Esc.
struct TornaAlleRiunioni: View {
    let azione: () -> Void

    var body: some View {
        Button(action: azione) {
            HStack(spacing: 5) { Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)); Text("Tutte le riunioni") }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.grigio)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
    }
}

/// Una riunione nell'elenco: nome, da dove viene, la sua onda e quanto dura. Un clic la apre.
/// Sotto una riunione, le battute che contengono il testo cercato: un clic apre il lettore in quel punto.
private struct BraniTrovati: View {
    let trovata: TrovataRiunione
    let cercato: String
    let apri: (TimeInterval) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(trovata.brani) { brano in
                Button { apri(brano.riga.tempo) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: Self.orologio(brano.riga.tempo)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Color.grigio)
                        Text(evidenziato(brano)).font(.system(size: 12.5)).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if trovata.totale > trovata.brani.count {
                Text("e altre %d battute".loc(trovata.totale - trovata.brani.count))
                    .font(.system(size: 11.5)).foregroundStyle(Color.grigio).padding(.vertical, 3).padding(.leading, 44)
            }
        }
        .padding(.leading, 60).padding(.trailing, 16).padding(.bottom, 6)
    }

    private func evidenziato(_ brano: TrovataRiunione.Brano) -> AttributedString {
        var chi = AttributedString((brano.riga.chi ?? "") + "  ")
        chi.font = .system(size: 12.5, weight: .semibold)
        var testo = AttributedString(brano.ritaglio)
        testo.foregroundColor = Color.grigio
        var da = testo.startIndex
        while let trovato = testo[da...].range(of: cercato, options: [.caseInsensitive, .diacriticInsensitive]) {
            testo[trovato].foregroundColor = Color.inchiostro
            testo[trovato].backgroundColor = Color.vermiglio.opacity(0.22)
            da = trovato.upperBound
        }
        return chi + testo
    }

    private static func orologio(_ secondi: TimeInterval) -> String {
        let totale = max(0, Int(secondi))
        return String(format: "%02d:%02d", totale / 60, totale % 60)
    }
}

private struct VoceElenco: View {
    let riunione: Riunione
    let attiva: Bool
    let lavora: Bool
    let riunioni: CoordinatoreRiunioni
    let azioni: AzioniRiunione
    let apri: () -> Void
    @State private var onda: OndaRiunione?
    @State private var sopra = false

    private var sotto: String {
        var pezzi = [riunione.inizio.formatted(.dateTime.hour().minute())]
        if riunione.importata == true { pezzi.append("Importata".loc) } else if let app = riunione.app, riunione.nome != nil { pezzi.append(app) }
        if let persone = riunione.persone, !persone.isEmpty {
            pezzi.append(persone.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }.map(\.value).joined(separator: ", "))
        }
        return pezzi.joined(separator: " · ")
    }

    var body: some View {
        Button(action: apri) {
            HStack(spacing: 14) {
                Image(systemName: attiva ? "record.circle" : (riunione.importata == true ? "arrow.down" : "person.2.fill"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(attiva ? Color.white : Color.vermiglio)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(attiva ? Color.vermiglio : Color.vermiglio.opacity(0.1)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(riunione.titolo.loc).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                    Text(sotto).font(.system(size: 12)).foregroundStyle(Color.grigio).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let stato = riunione.statoBreve(attiva: attiva, lavora: lavora) {
                    VStack(alignment: .trailing, spacing: 6) {
                        Chip(testo: stato, colore: attiva || lavora || stato == "Non riuscita" ? .vermiglio : nil)
                        if lavora { BarraLavoro().frame(width: 150) }
                    }
                } else if let onda, !onda.livelli.isEmpty {
                    // Una barra ogni due: nell'elenco basta la sagoma.
                    let mezze = stride(from: 0, to: onda.livelli.count - 1, by: 2).map { max(onda.livelli[$0], onda.livelli[$0 + 1]) }
                    Onda(livelli: mezze) { n in onda.tu[min(onda.tu.count - 1, n * 2)] ? Color.vermiglio : Color.persona(0) }
                        .frame(width: 190, height: 26)
                }
                if !attiva {
                    Text(riunione.durataBreve).font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Color.grigio)
                        .frame(width: 62, alignment: .trailing)
                }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.inchiostro.opacity(sopra ? 0.6 : 0.25))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
            .shadow(color: Color.inchiostro.opacity(sopra ? 0.12 : 0.06), radius: sopra ? 12 : 8, y: 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
        .contextMenu { MenuRiunione(azioni: azioni) }
        .task(id: riunione.trascrizione) {
            guard !attiva, riunione.stato != .inCorso else { return }
            onda = await riunioni.onda(per: riunione.id)
        }
    }
}

/// Le voci del menu di una riunione. Cambiare nome si fa dal titolo, con un doppio clic.
struct MenuRiunione: View {
    let azioni: AzioniRiunione

    var body: some View {
        if let riprova = azioni.riprova { Button("Trascrivi di nuovo", action: riprova) }
        Button("Mostra nel Finder", action: azioni.mostra)
        Divider()
        Button("Elimina", role: .destructive, action: azioni.elimina)
    }
}

/// Il titolo di una riunione nel dettaglio: un doppio clic (o «Dai un nome») lo cambia.
struct TitoloRiunione: View {
    let riunione: Riunione
    let rinomina: ((String) -> Void)?
    @State private var cambia = false
    @State private var bozza = ""
    @FocusState private var dentro: Bool

    var body: some View {
        if cambia {
            TextField("Nome della riunione", text: $bozza)
                .textFieldStyle(.plain)
                .font(Caratteri.titolo(22, peso: 750))
                .focused($dentro)
                .onSubmit { salva() }
                .onExitCommand { cambia = false }
                .onChange(of: dentro) { _, ora in if !ora, cambia { salva() } }
        } else if riunione.nome != nil || rinomina == nil {
            Text(riunione.titolo.loc).font(Caratteri.titolo(22, peso: 750)).tracking(-0.3).lineLimit(2)
                .onTapGesture(count: 2) { inizia() }
                .help("Doppio clic per cambiare nome")
        } else {
            Button(action: inizia) {
                HStack(spacing: 6) {
                    Text("Dai un nome")
                    Image(systemName: "pencil").font(.system(size: 14, weight: .semibold))
                }
                .font(Caratteri.titolo(22, peso: 750))
                .foregroundStyle(Color.vermiglio)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func inizia() {
        guard rinomina != nil else { return }
        bozza = riunione.nome ?? ""
        cambia = true
        // Il campo nasce in questo giro: il cursore ci entra al prossimo.
        Task { dentro = true }
    }

    private func salva() {
        guard cambia else { return }
        cambia = false
        rinomina?(bozza)
    }
}

/// Il dettaglio di una riunione che non si puo' ancora leggere: in corso, in attesa, in trascrizione o non riuscita.
private struct AttesaRiunione: View {
    let riunione: Riunione
    let attiva: Bool
    let lavora: Bool
    let azioni: AzioniRiunione
    let chiudi: () -> Void

    private var spiegazione: String {
        if attiva { return "La registrazione è in corso. Quando la fermi, Staysaid la trascrive da solo." }
        if lavora { return "Sto trascrivendo. Per un'ora di riunione servono pochi minuti." }
        let stato = riunione.trascrizione ?? .daFare
        switch stato {
        case .fallita: return riunione.erroreTrascrizione ?? "Trascrizione non riuscita"
        case .fatta: return "Il file del testo non è più dov'era. Puoi trascriverla di nuovo."
        case .daFare, .inCorso:
            return riunione.durata < 3 ? "È troppo breve per essere trascritta da sola." : "Aspetta il suo turno: Staysaid trascrive una riunione alla volta."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TornaAlleRiunioni(azione: chiudi).padding(.bottom, 8)
            TitoloRiunione(riunione: riunione, rinomina: attiva ? nil : azioni.rinomina)
            Text("\(riunione.inizio.formatted(.dateTime.day().month(.wide).hour().minute()))\(attiva ? "" : " · \(riunione.durataBreve)")")
                .font(.system(size: 13)).foregroundStyle(Color.grigio)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    if attiva { Circle().fill(Color.brace).frame(width: 8, height: 8) }
                    Text((riunione.statoBreve(attiva: attiva, lavora: lavora) ?? "Trascritta").loc)
                        .font(.system(size: 14, weight: .bold))
                }
                Text(spiegazione.loc).font(.system(size: 13.5)).foregroundStyle(Color.carta.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
                if lavora { BarraLavoro() }
                if !attiva, !lavora, let riprova = azioni.riprova {
                    Button("Trascrivi di nuovo", action: riprova).buttonStyle(PulsanteCapsula())
                }
            }
            .foregroundStyle(Color.carta)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.inchiostro))
            .padding(.top, 12)
            if !attiva {
                HStack(spacing: 14) {
                    Button("Mostra nel Finder", action: azioni.mostra)
                    Button("Elimina", action: azioni.elimina)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.grigio)
                .padding(.top, 8)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 30)
    }
}

/// Le voci da confermare, raccolte per nome: una frase di ognuna, e si dice si' o no senza aprire la riunione.
private struct RevisioneVoci: View {
    let voci: [VoceDaConfermare]
    let riunioni: [Riunione]
    let audio: (UUID) async -> [URL]
    let apri: (VoceDaConfermare) -> Void
    @State private var ascolto = AscoltoEstratto()
    let conferma: ([VoceDaConfermare]) -> Void
    let rifiuta: (VoceDaConfermare) -> Void

    private var gruppi: [(nome: String, voci: [VoceDaConfermare])] {
        Dictionary(grouping: voci, by: \.proposta.nome).map { ($0.key, $0.value) }
            .sorted { $0.nome.localizedCaseInsensitiveCompare($1.nome) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Voci da confermare").font(.system(size: 13)).foregroundStyle(Color.grigio)
                Spacer()
            }
            .padding(.horizontal, 24)
            .frame(height: 30)
            if voci.isEmpty {
                Vuoto(titolo: "Niente da confermare", simbolo: "person.wave.2",
                      descrizione: "Quando Staysaid riconosce una voce a cui hai già dato un nome, la trovi qui.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(gruppi, id: \.nome) { gruppo in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: gruppo.nome).font(.system(size: 15, weight: .semibold))
                                Text(gruppo.voci.count == 1 ? "In 1 riunione".loc : "In %d riunioni".loc(gruppo.voci.count))
                                    .font(.system(size: 12.5)).foregroundStyle(Color.grigio)
                                Spacer()
                                if gruppo.voci.count > 1 {
                                    Button("Sì, in tutte e %d".loc(gruppo.voci.count)) { conferma(gruppo.voci) }
                                        .buttonStyle(PulsanteCapsula())
                                }
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, 10)
                            ForEach(gruppo.voci) { voce in scheda(voce) }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 28)
                }
                .scrollIndicators(.never)
                .sfumaBordi()
            }
        }
        .padding(.top, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDisappear { ascolto.ferma() }
    }

    private func scheda(_ voce: VoceDaConfermare) -> some View {
        let riunione = riunioni.first { $0.id == voce.riunione }
        let chi = riunione?.persone?[String(voce.proposta.numero)] ?? "Persona \(voce.proposta.numero)"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text((riunione?.titolo ?? "").loc).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                if let inizio = riunione?.inizio {
                    Text(inizio.formatted(.dateTime.day().month(.wide).hour().minute()))
                        .font(.system(size: 12)).foregroundStyle(Color.grigio).lineLimit(1)
                }
                Spacer()
            }
            if !voce.estratto.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    Button {
                        if ascolto.attiva == voce.id { ascolto.ferma() } else {
                            Task { ascolto.suona(voce, file: await audio(voce.riunione)) }
                        }
                    } label: {
                        Image(systemName: ascolto.attiva == voce.id ? "stop.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.vermiglio))
                    }
                    .buttonStyle(.plain)
                    .help("Ascolta questa frase".loc)
                    .accessibilityLabel((ascolto.attiva == voce.id ? "Ferma" : "Ascolta questa frase").loc)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: "«\(voce.estratto)»").font(.system(size: 14)).lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(String(format: "%02d:%02d", Int(voce.tempo) / 60, Int(voce.tempo) % 60))
                            .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Color.grigio)
                    }
                }
            }
            HStack(spacing: 8) {
                Text("%@ sembra %@".loc(chi.nomeMostrato, voce.proposta.nome)).font(.system(size: 12.5)).foregroundStyle(Color.grigio).lineLimit(1)
                Button("Apri in questo punto") { apri(voce) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.vermiglio)
                Spacer()
                Button("Sì, è %@".loc(voce.proposta.nome)) { conferma([voce]) }
                    .buttonStyle(PulsanteCapsula())
                Button("Non è %@".loc(voce.proposta.nome)) { rifiuta(voce) }
                    .buttonStyle(PulsanteCapsula(pieno: false))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
        .shadow(color: Color.inchiostro.opacity(0.06), radius: 8, y: 3)
    }
}

/// Fa sentire la frase di una scheda: solo quel pezzo dell'audio degli altri, poi si ferma.
@MainActor @Observable
private final class AscoltoEstratto {
    /// La scheda che sta suonando.
    private(set) var attiva: String?
    @ObservationIgnored private var lettore: AVAudioPlayer?
    @ObservationIgnored private var fine: Task<Void, Never>?

    func suona(_ voce: VoceDaConfermare, file: [URL]) {
        ferma()
        // Le altre persone stanno nella traccia di sistema; una riunione importata ha un file solo.
        guard let traccia = file.first(where: { $0.lastPathComponent.hasPrefix(Traccia.sistema.rawValue) }) ?? file.first,
              let nuovo = try? AVAudioPlayer(contentsOf: traccia) else { return }
        nuovo.currentTime = min(voce.tempo, max(0, nuovo.duration - 1))
        guard nuovo.play() else { return }
        lettore = nuovo
        attiva = voce.id
        let durata = max(2, voce.fine - voce.tempo)
        fine = Task { [weak self] in
            try? await Task.sleep(for: .seconds(durata))
            if !Task.isCancelled { self?.ferma() }
        }
    }

    func ferma() {
        fine?.cancel(); fine = nil
        lettore?.stop(); lettore = nil
        attiva = nil
    }
}

import AppKit
import Foundation
import Observation
import VoceCore

/// All the parts of the app, assembled once at launch.
@MainActor
final class Ambiente {
    /// `STAYSAID_DATI` moves the data elsewhere: for previews, which must not touch the real data.
    static let cartellaDati = CartellaDati.url
    static let modello = cartellaDati.appendingPathComponent("modelli/cohere-transcribe-2.0-Q8_0.gguf")
    static let modelloParlanti = cartellaDati.appendingPathComponent("modelli/Nemotron-3-Diarization-Q8_0.gguf")
    static let motore = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        .deletingLastPathComponent().appendingPathComponent("staysaid-engine")
    /// The files Staysaid downloads on first launch, with expected size and hash.
    static let modelliRemoti = [
        ModelloRemoto(nome: "Cohere Transcribe 2",
                      indirizzo: URL(string: "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q8_0.gguf")!,
                      destinazione: modello, byte: 2_352_361_856,
                      sha256: "5541edf296d1c2eac72aa299d653ad750dc1161c8986e1a3df560c3f1507d9ca"),
        ModelloRemoto(nome: "Nemotron 3 Diarization",
                      indirizzo: URL(string: "https://huggingface.co/handy-computer/Nemotron-3-Diarization-gguf/resolve/main/Nemotron-3-Diarization-Q8_0.gguf")!,
                      destinazione: modelloParlanti, byte: 108_664_384,
                      sha256: "8bb6dbb3de10c94f2b413e83e0219f6a7c4a86e3a9be3074e2b46e17b9770028"),
    ]
    /// The model for voices across meetings: optional, downloaded only when the feature is turned on in Settings.
    /// It's a Core ML folder: one remote file for each file it contains.
    static let modelloVoci = cartellaDati.appendingPathComponent("modelli/\(ImpronteCoreML.nomeModello).mlmodelc", isDirectory: true)
    static let modelliVoci: [ModelloRemoto] = [
        ("coremldata.bin", 359, "6feb2472a71fa9d8a84020c85206138a4f6261c565c9884bf518d59dd5838da7"),
        ("metadata.json", 2_738, "ddc4858b4051254098015cd0b97080149839d697faf7b036f933190e70b26758"),
        ("model.mil", 706_900, "2850f775d6ba659f01f616fed77ce6a45a25de3eb7e4bf3a4b07b658be4e13dd"),
        ("analytics/coremldata.bin", 243, "d2b1fcde6121aea3ff0e14c1dc50d09dacb0314a2e89156353c31804230a422f"),
        ("weights/weight.bin", 7_243_904, "34004f6798d35cad7071e2fdc67e63faaa782f53697e1cb49bcb452cf81ae151"),
    ].map { file, byte, sha in
        ModelloRemoto(nome: "WeSpeaker",
                      indirizzo: URL(string: "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/main/\(ImpronteCoreML.nomeModello).mlmodelc/\(file)")!,
                      destinazione: modelloVoci.appendingPathComponent(file), byte: Int64(byte), sha256: sha)
    }
    static var modelloVociPresente: Bool { modelliVoci.allSatisfy(\.presente) }
    /// The recap engine: llama.cpp's server, next to the app's own program. Missing in a build made without `scripts/prepara-recap.sh`.
    static let motoreRecap = motore.deletingLastPathComponent().appendingPathComponent("staysaid-recap")
    /// The models a recap can be written with: optional, downloaded only from Settings.
    static let modelliRecap = ModelliRecap.tutti(in: cartellaDati.appendingPathComponent("modelli", isDirectory: true))
    /// While the recap engine runs its process id is here: a launch after a crash finds it and ends it.
    static let registroRecap = cartellaDati.appendingPathComponent("recap.pid")
    /// Memory of this Mac, in GB.
    static let ramGB = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded())
    /// The model picked in Settings, or the one proposed for this Mac.
    static var modelloRecapScelto: ModelloLocaleRecap {
        let id = Scelte.recapModello ?? ModelliRecap.proposto(ramGB: ramGB)
        return modelliRecap.first { $0.id == id } ?? modelliRecap[0]
    }
    /// What the recap tab can offer right now.
    static func prontoRecap() -> ProntoRecap {
        if Scelte.recapAutore == .assistente { return .assistente }
        guard FileManager.default.isExecutableFile(atPath: motoreRecap.path) else { return .senzaMotore }
        return modelloRecapScelto.file.presente ? .mac : .senzaModello
    }
    /// Here another program (Capo's watchdog) leaves the title and people's names, one file per meeting.
    static let esiti = cartellaDati.appendingPathComponent("esiti", isDirectory: true)
    static let silenzio = cartellaDati.appendingPathComponent("silenzio.wav")

    let archivio: Archivio
    let coordinatore: Coordinatore
    let preparazione = Preparazione(modelli: Ambiente.modelliRemoti)
    /// The voice model download, started by the toggle in Settings.
    let preparazioneVoci = Preparazione(modelli: Ambiente.modelliVoci)
    let indicatore: Indicatore
    /// Nil if the meeting store can't be opened: dictation works anyway.
    let riunioni: CoordinatoreRiunioni?
    /// Present when there are meetings.
    let trascrizione: TrascrizioneRiunioni?
    /// The recap of meetings: nil when there are no meetings.
    let porteRecap: PorteRecap?
    /// One download per recap model, by model id.
    let scarichiRecap: [String: ScaricoRecap] = Dictionary(uniqueKeysWithValues: Ambiente.modelliRecap.map { ($0.id, ScaricoRecap(modello: $0)) })
    private var segnaleRecap: (any NSObjectProtocol)?
    private let rilevatore: RilevatoreChiamate?
    /// Pauses what is playing while a dictation is recorded. While another app holds the microphone
    /// there is a call: what plays is the call, and the key would start the music.
    private let musica = MusicaInPausa(suona: { MusicaInPausa.qualcosaSuona() && !RilevatoreChiamate.usaIlMicrofono() })
    private let domanda: DomandaRiunione?
    private let pillola: PillolaRiunione?
    private let supervisore: SupervisoreMotore
    /// Kept here to close it on quit: an orphan child would keep transcribing with the model in memory.
    private let motoreRiunioni: SupervisoreMotore?
    private let tasto = AscoltoTasto()
    private let registratore: RegistratoreMicrofono
    private var scaldaInCorso = false
    private var pressione: (any DispatchSourceMemoryPressure)?

    init() {
        let archivio: Archivio
        do {
            try FileManager.default.createDirectory(at: Self.cartellaDati, withIntermediateDirectories: true)
            archivio = try Archivio(cartella: Self.cartellaDati)
        } catch {
            Self.esciConErrore("Staysaid non riesce a usare la cartella dei dati in Application Support.")
        }
        self.archivio = archivio
        let percorsoModello = Self.modello.path
        let supervisore = SupervisoreMotore(eseguibile: Self.motore, argomentiAllAvvio: { [percorsoModello] },
                                            attesaInattivita: { .seconds(Scelte.minutiModello * 60) })
        self.supervisore = supervisore

        let indicatore = Indicatore()
        self.indicatore = indicatore
        let modelloIndicatore = indicatore.modello
        let rimando = Rimando()
        let registratore = RegistratoreMicrofono(silenzioMassimo: Scelte.silenzioMassimo,
            suSilenzio: { Task { @MainActor in rimando.silenzio?() } },
            suLivello: { livello in Task { @MainActor in modelloIndicatore.livello = livello } }
        )
        let coordinatore = Coordinatore(trascrittore: supervisore, registratore: registratore,
                                        inseritore: InseritoreTesto(), archivio: archivio,
                                        invio: .diSistema(programmi: { ProgrammiInvio.elenco }))
        self.coordinatore = coordinatore
        self.registratore = registratore
        rimando.silenzio = { coordinatore.silenzioRaggiunto() }

        if let archivioRiunioni = Self.apriArchivioRiunioni() {
            let muto = InterruttoreMuto()
            let controllo = ControlloTracce()
            let riunioni = CoordinatoreRiunioni(microfono: RegistratoreRiunioneMicrofono(muto: muto, controllo: controllo),
                                                sistema: RegistratoreSistema(controllo: controllo),
                                                archivio: archivioRiunioni, lettoreMuto: LettoreMutoAccessibilita(), interruttore: muto,
                                                controllo: controllo)
            self.riunioni = riunioni
            riunioni.chiedere = { chiamata in
                Scelte.chiediRiunione
                    && !ProgrammiSenzaDomanda.lista.contains { MacchinaChiamate.radice(di: $0) == chiamata.id }
            }
            riunioni.viva = { chiamata in
                await Task.detached { RilevatoreChiamate.usaIlMicrofono(chiamata.id) }.value
            }
            rilevatore = RilevatoreChiamate { [weak riunioni] evento in riunioni?.ricevi(evento) }
            domanda = DomandaRiunione(riunioni: riunioni)
            // A separate engine: a long meeting must not stall dictation.
            let principale = Self.modello.path, parlanti = Self.modelloParlanti.path
            let motoreRiunioni = SupervisoreMotore(eseguibile: Self.motore, argomentiAllAvvio: {
                var argomenti = [principale]
                if FileManager.default.fileExists(atPath: parlanti) { argomenti.append(parlanti) }
                return argomenti
            }, inattivita: .seconds(60))
            self.motoreRiunioni = motoreRiunioni
            // Each engine holds its own copy of the model: one that starts asks the other, if idle, to leave first.
            Task {
                // The rest time covers the gaps inside one job: a meeting is several requests in a row.
                await motoreRiunioni.quandoAvvia { [weak supervisore] in await supervisore?.rilascia(seFermoDa: .seconds(10)) }
                await supervisore.quandoAvvia { [weak motoreRiunioni] in await motoreRiunioni?.rilascia(seFermoDa: .seconds(10)) }
            }
            let trascrizione = TrascrizioneRiunioni(archivio: archivioRiunioni, motore: motoreRiunioni, separatore: SeparatoreEco(),
                                                dizionario: { [archivio] in await archivio.dizionario() },
                                                cartellaTesti: { CartellaTesti.url })
            let impronte = ImpronteCoreML(modello: Self.modelloVoci)
            trascrizione.calcolatoreImpronte = { Scelte.riconosciVoci && Ambiente.modelloVociPresente ? impronte : nil }
            self.trascrizione = trascrizione
            pillola = PillolaRiunione(riunioni: riunioni) { [trascrizione] id, nome in
                Task { await trascrizione.rinomina(id, nome: nome) }
            }
            // The recap model is the heaviest thing Staysaid runs: it waits for recording and transcription to be over,
            // asks the transcription engines for their memory back, and exists only while it writes.
            let motoreRecap = Self.motoreRecap, registroRecap = Self.registroRecap
            let recap = CoordinatoreRecap(agganci: .init(
                cartella: { id in
                    guard await archivioRiunioni.riunioni().contains(where: { $0.id == id }) else { return nil }
                    return await archivioRiunioni.cartella(per: id)
                },
                testo: { id in
                    guard let r = await archivioRiunioni.riunioni().first(where: { $0.id == id }), r.trascrizione == .fatta,
                          let percorso = r.testo, let contenuto = try? String(contentsOfFile: percorso, encoding: .utf8) else { return nil }
                    return TestoRiunione.leggi(contenuto)
                },
                libero: { [weak riunioni, weak trascrizione] in
                    guard let riunioni, let trascrizione, trascrizione.inCorso == nil else { return false }
                    switch riunioni.stato {
                    case .nessuna, .chiede: return true
                    default: return false
                    }
                },
                prepara: { [supervisore, motoreRiunioni] in
                    await motoreRiunioni.rilascia()
                    await supervisore.rilascia(seFermoDa: .seconds(10))
                },
                apri: {
                    let modello = await Ambiente.modelloRecapScelto
                    let server = ServerRecap(eseguibile: motoreRecap, modello: modello.file.destinazione, registro: registroRecap)
                    try await server.avvia()
                    return (server, .mac(modello: modello.nome))
                },
                conRiassunto: { Scelte.recapRiassunto }))
            let porte = PorteRecap(coordinatore: recap)
            porte.pronto = { Ambiente.prontoRecap() }
            porteRecap = porte
        } else {
            porteRecap = nil
            riunioni = nil
            trascrizione = nil
            motoreRiunioni = nil
            rilevatore = nil
            domanda = nil
            pillola = nil
        }
    }

    /// On quit: stops the engines, so no child process outlives the app.
    func chiudiMotori() async {
        await porteRecap?.coordinatore.chiudi()
        await motoreRiunioni?.chiudi()
        await supervisore.chiudi()
    }

    /// When macOS runs short on memory an idle engine gives the model back within seconds, not minutes.
    private func seguiMemoria() {
        let sorgente = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        sorgente.setEventHandler { [supervisore, motoreRiunioni, weak sorgente] in
            guard let evento = sorgente?.data else { return }
            let scarsa = evento.contains(.warning) || evento.contains(.critical)
            Task {
                await supervisore.memoria(scarsa: scarsa)
                await motoreRiunioni?.memoria(scarsa: scarsa)
            }
        }
        sorgente.resume()
        pressione = sorgente
    }

    private static func apriArchivioRiunioni() -> ArchivioRiunioni? {
        let cartella = cartellaDati.appendingPathComponent("riunioni", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
            return try ArchivioRiunioni(cartella: cartella)
        } catch {
            return nil
        }
    }

    /// Call once, after the app has launched.
    func avvia() {
        Self.scriviSilenzio()
        seguiMemoria()
        let archivio = archivio, coordinatore = coordinatore
        // Staysaid stays open for weeks: old audio is cleaned up at launch and then every hour.
        Task {
            while !Task.isCancelled {
                // Zero days means "keep forever".
                if Scelte.giorniAudio > 0 { _ = try? await archivio.pulisciAudio(oltre: Scelte.giorniAudio) }
                await coordinatore.ricarica()
                try? await Task.sleep(for: .seconds(3600))
            }
        }

        tasto.suAzione = { [coordinatore] azione in
            switch azione {
            case .premuto: coordinatore.premuto()
            case .tocco: coordinatore.tocco()
            case .tenuta: coordinatore.tenuta()
            case .disturbo: coordinatore.disturbo()
            case .annulla: coordinatore.annulla()
            case .ripeti: coordinatore.ripeti()
            }
        }
        // Without the Accessibility permission listening doesn't start: retry until it's granted.
        Task { [tasto] in
            while !tasto.avvia() {
                try? await Task.sleep(for: .seconds(2))
            }
        }

        coordinatore.suInserimento = { [indicatore] esito in
            switch esito {
            case .inserito: break
            case .nonConfermato: indicatore.avviso("Se il testo non compare, premi ⌘V", errore: false, per: .seconds(2))
            case .negliAppunti: indicatore.avviso("Testo copiato: premi ⌘V", errore: false, per: .seconds(2))
            }
        }
        coordinatore.suAvviso = { [indicatore] avviso in
            let testo = switch avviso {
            case .troppoCorta: "Troppo corta: niente da scrivere"
            case .nessunaParola: "Nessuna parola riconosciuta"
            case .annullata: "Dettatura annullata"
            case .fermataPerSilenzio: "Fermata per silenzio"
            }
            indicatore.avviso(testo, errore: false, per: .seconds(2))
        }
        applicaScelte()
        osservaStato()
        avviaRiunioni()
    }

    /// Passes the Settings choices to whoever records and transcribes. Call again on every change.
    func applicaScelte() {
        Microfoni.scelto = Scelte.microfono
        tasto.tasto = Scelte.tasto
        coordinatore.opzioni = { OpzioniDettatura(stile: Scelte.stile, lingua: Scelte.lingua) }
        Task { [registratore] in await registratore.imposta(silenzioMassimo: Scelte.silenzioMassimo) }
    }

    private func avviaRiunioni() {
        guard let riunioni, let rilevatore, let trascrizione else { return }
        riunioni.suAvviso = { [indicatore] testo, errore in
            indicatore.avviso(testo, errore: errore, per: .seconds(4))
        }
        riunioni.suSalvata = { [trascrizione, pillola] in
            trascrizione.controlla()
            pillola?.chiediNomeDopoLaRegistrazione()
        }
        // Once the text is ready, ask for a name again if the meeting has none yet: applies to imported audio too.
        trascrizione.suTrascritta = { [riunioni, pillola, porteRecap] id in
            // «Dopo ogni riunione»: queued here, it starts once the transcription is really over.
            if Scelte.recap, Scelte.recapDopoRiunione, Ambiente.prontoRecap() == .mac { porteRecap?.coordinatore.chiedi(id) }
            Task {
                await riunioni.ricarica()
                guard let r = riunioni.riunioni.first(where: { $0.id == id }), r.nome == nil else { return }
                pillola?.chiediNome(r, trascritta: true)
            }
        }
        trascrizione.suCambio = { [riunioni] in Task { await riunioni.ricarica() } }
        trascrizione.suAvviso = { [indicatore] testo, errore in
            indicatore.avviso(testo, errore: errore, per: .seconds(4))
        }
        Task { await riunioni.ricarica() }
        try? FileManager.default.createDirectory(at: Self.esiti, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        Task { [trascrizione] in
            while !Task.isCancelled {
                await trascrizione.leggiEsiti(in: Self.esiti)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        // An engine left behind by a crash would keep gigabytes of memory: end it. Off the main thread, it can wait two seconds.
        let registroRecap = Self.registroRecap, motoreRecap = Self.motoreRecap
        Task.detached { ServerRecap.spegniRimasto(registro: registroRecap, eseguibile: motoreRecap) }
        // An assistant saved a recap, or a speaker got a name: the views read the file again.
        if let porteRecap {
            segnaleRecap = SegnaleRecap.ascolta { _ in Task { @MainActor in porteRecap.coordinatore.segnala() } }
        }
        osservaScarichiRecap()
        trascrizione.controlla()
        osservaRiunioni()
        rilevatore.avvia()
    }

    /// The models on disk, to notice when one arrives or goes.
    private var modelliRecapPronti: Set<String> = []

    /// A model that finishes downloading, or is deleted, changes what the recap tab can offer: the views look again.
    private func osservaScarichiRecap() {
        let pronti = withObservationTracking {
            Set(scarichiRecap.filter { $0.value.stato == .pronto }.keys)
        } onChange: {
            Task { @MainActor in self.osservaScarichiRecap() }
        }
        if pronti != modelliRecapPronti {
            modelliRecapPronti = pronti
            porteRecap?.coordinatore.segnala()
        }
    }

    private func osservaRiunioni() {
        guard let riunioni else { return }
        withObservationTracking {
            _ = riunioni.stato
        } onChange: {
            Task { @MainActor in self.osservaRiunioni() }
        }
        domanda?.segui(riunioni.stato)
        pillola?.segui(riunioni.stato)
        if case .registra(let r) = riunioni.stato, r.id != nomeCercato {
            nomeCercato = r.id
            proponiNome(r)
        }
    }

    /// The last meeting the calendar was checked for: only once per meeting.
    private var nomeCercato: UUID?

    /// As soon as recording starts: the current event's title becomes the name. A manual change wins.
    private func proponiNome(_ riunione: Riunione) {
        guard riunione.nome == nil, let trascrizione else { return }
        Task {
            if CalendarioRiunioni.permesso == .notDetermined { await CalendarioRiunioni.chiedi() }
            guard let titolo = CalendarioRiunioni.titolo(adesso: riunione.inizio) else { return }
            // The person may have typed one in the meantime.
            guard self.riunioni?.riunioni.first(where: { $0.id == riunione.id })?.nome == nil else { return }
            await trascrizione.rinomina(riunione.id, nome: titolo)
        }
    }

    private func osservaStato() {
        withObservationTracking {
            _ = coordinatore.stato
        } onChange: {
            Task { @MainActor in self.osservaStato() }
        }
        statoCambiato()
    }

    private var ultimoStato: StatoDettatura?

    private func statoCambiato() {
        let stato = coordinatore.stato
        guard stato != ultimoStato else { return }
        if Scelte.suoni {
            let prima = if case .registra = ultimoStato { true } else { false }
            let ora = if case .registra = stato { true } else { false }
            if ora != prima { NSSound(named: ora ? "Tink" : "Pop")?.play() }
        }
        ultimoStato = stato
        if case .registra = stato { tasto.annullaAttivo = true; scalda() } else { tasto.annullaAttivo = false }
        // While a dictation is being recorded the engine stays, whatever the idle time or the memory pressure.
        let registra = if case .registra = stato { true } else { false }
        Task { [supervisore] in await supervisore.trattieni(registra) }
        musica.dettatura(registra: registra, permesso: Scelte.musicaInPausa && riunioni?.stato.staRegistrando != true)
        if case .errore(let messaggio) = stato {
            indicatore.avviso(messaggio, errore: true, per: .seconds(4))
        }
        indicatore.segui(stato)
    }

    /// A request on a short silence gets the model loaded before it's really needed.
    private func scalda() {
        guard !scaldaInCorso, FileManager.default.fileExists(atPath: Self.modello.path),
              FileManager.default.fileExists(atPath: Self.silenzio.path) else { return }
        scaldaInCorso = true
        let supervisore = supervisore
        Task {
            _ = try? await supervisore.trascrivi(Self.silenzio, stile: .pulito)
            self.scaldaInCorso = false
        }
    }

    /// Half a second of silence, 16 kHz mono 16-bit PCM WAV.
    private static func scriviSilenzio() {
        guard !FileManager.default.fileExists(atPath: silenzio.path) else { return }
        let campioni = 8_000
        let byteDati = UInt32(campioni * 2)
        var d = Data()
        func scrivi<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); scrivi(36 + byteDati)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); scrivi(UInt32(16))
        scrivi(UInt16(1)); scrivi(UInt16(1)); scrivi(UInt32(16_000)); scrivi(UInt32(32_000))
        scrivi(UInt16(2)); scrivi(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); scrivi(byteDati)
        d.append(Data(count: Int(byteDati)))
        try? d.write(to: silenzio, options: .atomic)
    }

    /// Quits Staysaid and reopens it as soon as the process has really exited (the new copy quits if it finds the old one).
    static func riavvia() {
        let aiuto = Process()
        aiuto.executableURL = URL(fileURLWithPath: "/bin/sh")
        aiuto.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                           String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try? aiuto.run()
        // On reopen the window comes back to the front, where the person was working.
        UserDefaults.standard.set(true, forKey: "riapriFinestra")
        NSApp.terminate(nil)
    }

    /// Revokes all of Staysaid's macOS permissions, as on a Mac that has never seen it.
    static func azzeraPermessi() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let comando = Process()
        comando.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        comando.arguments = ["reset", "All", id]
        try? comando.run()
        comando.waitUntilExit()
        UserDefaults.standard.removeObject(forKey: "audioChiamateFunziona")
    }

    static func esciConErrore(_ testo: String) -> Never {
        let avviso = NSAlert()
        avviso.messageText = "Staysaid non può partire".loc
        avviso.informativeText = testo.loc
        avviso.runModal()
        exit(1)
    }
}

/// Where meeting transcripts are written; the user picks it in Settings.
enum CartellaTesti {
    private static let chiave = "cartellaTesti"
    static let predefinita = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Staysaid", isDirectory: true)

    static var url: URL {
        get {
            guard let percorso = UserDefaults.standard.string(forKey: chiave), !percorso.isEmpty else { return predefinita }
            return URL(fileURLWithPath: percorso, isDirectory: true)
        }
        set { UserDefaults.standard.set(newValue.path, forKey: chiave) }
    }
}

/// The user's dictation choices, kept in preferences.
enum Scelte {
    private static var d: UserDefaults { .standard }

    /// Dictation languages offered in the menu, each named in its own language.
    static let lingue: [(codice: String, nome: String)] = [
        ("it", "Italiano"), ("en", "English"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
        ("pt", "Português"), ("nl", "Nederlands"), ("pl", "Polski"), ("el", "Ελληνικά"), ("ar", "العربية"),
        ("vi", "Tiếng Việt"), ("zh", "中文"), ("ja", "日本語"), ("ko", "한국어"),
    ]

    /// "auto" or a code. Defaults to the Mac's language, if it's among those offered.
    static var codiceLingua: String {
        get {
            if let scelta = d.string(forKey: "linguaDettatura") { return scelta }
            let mac = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? ""
            return lingue.contains { $0.codice == mac } ? mac : "auto"
        }
        set { d.set(newValue, forKey: "linguaDettatura") }
    }

    /// Nil: the model detects it.
    static var lingua: String? { codiceLingua == "auto" ? nil : codiceLingua }

    static var stile: Stile {
        get { Stile(rawValue: d.string(forKey: "stileDettatura") ?? "") ?? .pulito }
        set { d.set(newValue.rawValue, forKey: "stileDettatura") }
    }

    /// Identifier of the chosen microphone; nil: the system one.
    static var microfono: String? {
        get { d.string(forKey: "microfono") }
        set { d.set(newValue, forKey: "microfono") }
    }

    /// Seconds of silence after which dictation stops by itself; zero: never.
    static var secondiSilenzio: Int {
        get { d.object(forKey: "secondiSilenzio") as? Int ?? 60 }
        set { d.set(newValue, forKey: "secondiSilenzio") }
    }

    static var silenzioMassimo: TimeInterval { secondiSilenzio > 0 ? TimeInterval(secondiSilenzio) : 86_400 }

    /// Days to keep dictation audio; zero: forever.
    static var giorniAudio: Int {
        get { d.object(forKey: "giorniAudio") as? Int ?? 7 }
        set { d.set(newValue, forKey: "giorniAudio") }
    }

    /// Minutes the dictation model stays in memory after the last use.
    static var minutiModello: Int {
        get { max(1, d.object(forKey: "minutiModello") as? Int ?? 10) }
        set { d.set(newValue, forKey: "minutiModello") }
    }

    static var tasto: TastoDettatura {
        get { TastoDettatura(rawValue: d.string(forKey: "tastoDettatura") ?? "") ?? .commandDestro }
        set { d.set(newValue.rawValue, forKey: "tastoDettatura") }
    }

    static var suoni: Bool {
        get { d.bool(forKey: "suoniDettatura") }
        set { d.set(newValue, forKey: "suoniDettatura") }
    }

    /// Pause what is playing while a dictation is recorded: off until the person turns it on.
    static var musicaInPausa: Bool {
        get { d.bool(forKey: "musicaInPausa") }
        set { d.set(newValue, forKey: "musicaInPausa") }
    }

    /// Commands from other programs (`staysaid://`) that turn the microphone on: off until the person turns them on.
    static var comandiEsterni: Bool {
        get { d.bool(forKey: "comandiEsterni") }
        set { d.set(newValue, forKey: "comandiEsterni") }
    }

    /// Ask whether to record when a call starts: on unless the person turns it off.
    static var chiediRiunione: Bool {
        get { d.object(forKey: "chiediRiunione") as? Bool ?? true }
        set { d.set(newValue, forKey: "chiediRiunione") }
    }

    /// Recognizing the same voice across meetings: off until the user turns it on.
    static var riconosciVoci: Bool {
        get { d.bool(forKey: "riconosciVoci") }
        set { d.set(newValue, forKey: "riconosciVoci") }
    }

    /// The recap of meetings: off until the person turns it on. While it is off nothing is downloaded and nothing runs.
    static var recap: Bool {
        get { d.bool(forKey: "recap") }
        set { d.set(newValue, forKey: "recap") }
    }

    /// Who writes the recap: the model on this Mac unless the person picks a connected assistant.
    static var recapAutore: AutoreScelto {
        get { AutoreScelto(rawValue: d.string(forKey: "recapAutore") ?? "") ?? .mac }
        set { d.set(newValue.rawValue, forKey: "recapAutore") }
    }

    /// The id of the model picked for the recap; nil until the person picks one, and then the one proposed for this Mac holds.
    static var recapModello: String? {
        get { d.string(forKey: "recapModello") }
        set { d.set(newValue, forKey: "recapModello") }
    }

    /// Write the recap as soon as a meeting is transcribed, without being asked.
    static var recapDopoRiunione: Bool {
        get { d.bool(forKey: "recapDopoRiunione") }
        set { d.set(newValue, forKey: "recapDopoRiunione") }
    }

    /// The kinds of points shown in a recap: all of them unless the person turns one off.
    static var recapTipi: Set<PuntoRecap.Tipo> {
        get { Set(PuntoRecap.Tipo.allCases.filter { d.object(forKey: "recapTipo." + $0.rawValue) as? Bool ?? true }) }
        set { for tipo in PuntoRecap.Tipo.allCases { d.set(newValue.contains(tipo), forKey: "recapTipo." + tipo.rawValue) } }
    }

    /// A few sentences on top of the recap. On unless turned off: on real meetings it is the part people read first.
    static var recapRiassunto: Bool {
        get { d.object(forKey: "recapRiassunto") as? Bool ?? true }
        set { d.set(newValue, forKey: "recapRiassunto") }
    }
}

/// Apps whose calls Staysaid recognises without asking whether to record.
enum ProgrammiSenzaDomanda {
    private static let chiave = "programmiSenzaDomanda"

    /// Bundle identifiers, as chosen by the person.
    static var lista: [String] {
        get { UserDefaults.standard.stringArray(forKey: chiave) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: chiave) }
    }
}

/// Apps where, after dictation, Staysaid also presses Return.
enum ProgrammiInvio {
    private static let chiave = "programmiInvio"
    static let predefiniti = ["com.apple.Terminal", "com.cmuxterm.app"]

    static var lista: [String] {
        get { UserDefaults.standard.stringArray(forKey: chiave) ?? predefiniti }
        set { UserDefaults.standard.set(newValue, forKey: chiave) }
    }

    static var elenco: Set<String> { Set(lista) }

    static func nome(_ identificativo: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identificativo) else { return identificativo }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

/// Forwards the recorder's silence to the coordinator, which is created later.
@MainActor
private final class Rimando {
    var silenzio: (() -> Void)?
}

/// If Staysaid is already running, this second copy quits.
@MainActor
/// Staysaid used to be called Voce: on first launch it brings over the old data and settings.
enum Trasloco {
    private static let vecchioId = "it.gianlucola.voce"
    /// The identifier the app had until 0.21: macOS keeps its settings under that name.
    private static let idDiPrima = "it.gianlucola.vocely"
    private static var fatto = false

    static func esegui() {
        guard !fatto else { return }
        fatto = true
        let fm = FileManager.default
        let supporto = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let vecchia = supporto.appendingPathComponent("Voce", isDirectory: true)
        let vecchiTesti = fm.homeDirectoryForCurrentUser.appendingPathComponent("Voce", isDirectory: true)
        // Voce's data went to the folder of the name that came next; from there `TraslocoStaysaid` carries it on.
        let cartelle = TraslocoStaysaid.Cartelle.vere
        let daPortare = fm.fileExists(atPath: vecchia.path) && !fm.fileExists(atPath: cartelle.vecchiDati.path)
            && !fm.fileExists(atPath: cartelle.nuoviDati.path)
        // The old Voce still running: two apps on the same key and the same files.
        if !NSRunningApplication.runningApplications(withBundleIdentifier: vecchioId).isEmpty {
            Ambiente.esciConErrore("Voce è ancora aperta. Esci da Voce (dalla sua icona nella barra dei menu), poi riapri Staysaid.")
        }
        if daPortare {
            do { try fm.moveItem(at: vecchia, to: cartelle.vecchiDati) } catch {
                Ambiente.esciConErrore("Staysaid non riesce a prendere i dati di Voce da Application Support.")
            }
        }
        // A copy from before the identifier changed, still open: the same files in two hands.
        // Not with the data folder set from outside: there the files are different ones.
        if ProcessInfo.processInfo.environment["STAYSAID_DATI"] == nil, Bundle.main.bundleIdentifier != idDiPrima,
           !NSRunningApplication.runningApplications(withBundleIdentifier: idDiPrima).isEmpty {
            Ambiente.esciConErrore("Una copia più vecchia di Staysaid è ancora aperta. Chiudila dalla sua icona nella barra dei menu, poi riapri Staysaid.")
        }
        let preferenze = UserDefaults.standard
        portaPreferenze(preferenze)
        // With the data folder set from outside (previews, trials) the real folders are not touched.
        defer { if ProcessInfo.processInfo.environment["STAYSAID_DATI"] == nil { portaAStaysaid(cartelle, preferenze) } }
        guard !preferenze.bool(forKey: "traslocoFatto") else { return }
        preferenze.set(true, forKey: "traslocoFatto")
        // macOS permissions don't carry over to the new name: the audio test must be redone.
        for (chiave, valore) in preferenze.persistentDomain(forName: vecchioId) ?? [:]
        where chiave != "audioChiamateFunziona" && preferenze.object(forKey: chiave) == nil {
            preferenze.set(valore, forKey: chiave)
        }
        // Anyone who had their transcripts in ~/Voce keeps them there.
        if preferenze.string(forKey: "cartellaTesti") == nil, fm.fileExists(atPath: vecchiTesti.path) {
            preferenze.set(vecchiTesti.path, forKey: "cartellaTesti")
        }
    }
}

extension Trasloco {
    /// Settings saved under the previous identifier come over once. macOS permissions do not: the first-run flow asks for them again.
    fileprivate static func portaPreferenze(_ preferenze: UserDefaults) {
        guard let id = Bundle.main.bundleIdentifier, id != idDiPrima, !preferenze.bool(forKey: "preferenzePortate") else { return }
        preferenze.set(true, forKey: "preferenzePortate")
        // Only what this app has not set itself: the global domain also answers for keys like the language.
        let mie = preferenze.persistentDomain(forName: id) ?? [:]
        for (chiave, valore) in preferenze.persistentDomain(forName: idDiPrima) ?? [:] where chiave != "audioChiamateFunziona" && mie[chiave] == nil {
            preferenze.set(valore, forKey: chiave)
        }
    }

    /// The folders that carried the app's previous name move to the new one, with the paths saved inside them.
    fileprivate static func portaAStaysaid(_ cartelle: TraslocoStaysaid.Cartelle, _ preferenze: UserDefaults) {
        let scelti = preferenze.string(forKey: "cartellaTesti").flatMap { $0.isEmpty ? nil : $0 }
        do {
            let esito = try TraslocoStaysaid.esegui(cartelle, testiScelti: scelti)
            // The choice pointed at the folder that has just moved.
            if esito.testiSpostati, scelti == cartelle.vecchiTesti.path { preferenze.set(cartelle.nuoviTesti.path, forKey: "cartellaTesti") }
        } catch {
            Ambiente.esciConErrore("Staysaid non riesce a spostare i suoi dati nella cartella nuova in Application Support. Chiudi le altre app che li stanno usando e riapri Staysaid.")
        }
    }
}

@MainActor
enum IstanzaUnica {
    static func esciSeGiaAperta() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let io = ProcessInfo.processInfo.processIdentifier
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != io }) {
            exit(0)
        }
    }
}

import AppKit
import Foundation
import Observation
import VoceCore

/// Tutti i pezzi dell'app, montati una volta all'avvio.
@MainActor
final class Ambiente {
    /// `VOCELY_DATI` porta altrove i dati: serve alle anteprime, che non devono toccare quelli veri.
    static let cartellaDati = CartellaDati.url
    static let modello = cartellaDati.appendingPathComponent("modelli/cohere-transcribe-2.0-Q8_0.gguf")
    static let modelloParlanti = cartellaDati.appendingPathComponent("modelli/Nemotron-3-Diarization-Q8_0.gguf")
    static let motore = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        .deletingLastPathComponent().appendingPathComponent("voce-motore")
    /// I file che Voce scarica al primo avvio, con dimensione e impronta attese.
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
    /// Il modello delle voci tra riunioni: facoltativo, si scarica solo accendendo la funzione nelle Impostazioni.
    /// E' una cartella Core ML: un file remoto per ogni file che contiene.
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
    /// Qui un altro programma (il guardiano di Capo) lascia titolo e nomi delle persone, un file per riunione.
    static let esiti = cartellaDati.appendingPathComponent("esiti", isDirectory: true)
    static let silenzio = cartellaDati.appendingPathComponent("silenzio.wav")

    let archivio: Archivio
    let coordinatore: Coordinatore
    let preparazione = Preparazione(modelli: Ambiente.modelliRemoti)
    /// Lo scaricamento del modello delle voci, avviato dall'interruttore nelle Impostazioni.
    let preparazioneVoci = Preparazione(modelli: Ambiente.modelliVoci)
    let indicatore: Indicatore
    /// Nil se l'archivio delle riunioni non si apre: la dettatura funziona lo stesso.
    let riunioni: CoordinatoreRiunioni?
    /// C'e' quando ci sono le riunioni.
    let trascrizione: TrascrizioneRiunioni?
    private let rilevatore: RilevatoreChiamate?
    private let domanda: DomandaRiunione?
    private let pillola: PillolaRiunione?
    private let supervisore: SupervisoreMotore
    /// Tenuto qui per chiuderlo all'uscita: un figlio orfano resterebbe a trascrivere con il modello in memoria.
    private let motoreRiunioni: SupervisoreMotore?
    private let tasto = AscoltoTasto()
    private let registratore: RegistratoreMicrofono
    private var scaldaInCorso = false

    init() {
        let archivio: Archivio
        do {
            try FileManager.default.createDirectory(at: Self.cartellaDati, withIntermediateDirectories: true)
            archivio = try Archivio(cartella: Self.cartellaDati)
        } catch {
            Self.esciConErrore("Staysaid non riesce a usare la cartella dei dati in Application Support.")
        }
        self.archivio = archivio
        let supervisore = SupervisoreMotore(eseguibile: Self.motore, argomenti: [Self.modello.path])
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
            rilevatore = RilevatoreChiamate { [weak riunioni] evento in riunioni?.ricevi(evento) }
            domanda = DomandaRiunione(riunioni: riunioni)
            // Un motore a parte: una riunione lunga non deve fermare la dettatura.
            let principale = Self.modello.path, parlanti = Self.modelloParlanti.path
            let motoreRiunioni = SupervisoreMotore(eseguibile: Self.motore, argomentiAllAvvio: {
                var argomenti = [principale]
                if FileManager.default.fileExists(atPath: parlanti) { argomenti.append(parlanti) }
                return argomenti
            }, inattivita: .seconds(60))
            self.motoreRiunioni = motoreRiunioni
            let trascrizione = TrascrizioneRiunioni(archivio: archivioRiunioni, motore: motoreRiunioni, separatore: SeparatoreEco(),
                                                dizionario: { [archivio] in await archivio.dizionario() },
                                                cartellaTesti: { CartellaTesti.url })
            let impronte = ImpronteCoreML(modello: Self.modelloVoci)
            trascrizione.calcolatoreImpronte = { Scelte.riconosciVoci && Ambiente.modelloVociPresente ? impronte : nil }
            self.trascrizione = trascrizione
            pillola = PillolaRiunione(riunioni: riunioni) { [trascrizione] id, nome in
                Task { await trascrizione.rinomina(id, nome: nome) }
            }
        } else {
            riunioni = nil
            trascrizione = nil
            motoreRiunioni = nil
            rilevatore = nil
            domanda = nil
            pillola = nil
        }
    }

    /// All'uscita: ferma i motori, così nessun figlio resta vivo dopo l'app.
    func chiudiMotori() async {
        await motoreRiunioni?.chiudi()
        await supervisore.chiudi()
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

    /// Da chiamare una volta, ad app avviata.
    func avvia() {
        Self.scriviSilenzio()
        let archivio = archivio, coordinatore = coordinatore
        // Voce resta aperta per settimane: l'audio vecchio si pulisce all'avvio e poi ogni ora.
        Task {
            while !Task.isCancelled {
                // Zero giorni vuol dire «tieni sempre».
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
        // Senza il permesso Accessibilita' l'ascolto non parte: si riprova finche' arriva.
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

    /// Porta le scelte delle Impostazioni a chi registra e trascrive. Da richiamare a ogni cambio.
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
        // A testo pronto, se la riunione non ha ancora un nome lo si richiede: vale anche per gli audio importati.
        trascrizione.suTrascritta = { [riunioni, pillola] id in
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
        trascrizione.controlla()
        osservaRiunioni()
        rilevatore.avvia()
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

    /// L'ultima riunione per cui si e' guardato il calendario: una volta sola per riunione.
    private var nomeCercato: UUID?

    /// Appena parte la registrazione: il titolo dell'evento in corso diventa il nome. Chi lo cambia a mano vince.
    private func proponiNome(_ riunione: Riunione) {
        guard riunione.nome == nil, let trascrizione else { return }
        Task {
            if CalendarioRiunioni.permesso == .notDetermined { await CalendarioRiunioni.chiedi() }
            guard let titolo = CalendarioRiunioni.titolo(adesso: riunione.inizio) else { return }
            // Nel frattempo puo' averlo scritto la persona.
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
        if case .errore(let messaggio) = stato {
            indicatore.avviso(messaggio, errore: true, per: .seconds(4))
        }
        indicatore.segui(stato)
    }

    /// Una richiesta su un breve silenzio tiene il modello caricato prima che serva davvero.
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

    /// Mezzo secondo di silenzio, WAV PCM 16 bit mono 16 kHz.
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

    /// Chiude Staysaid e la riapre appena il processo e' uscito davvero (la copia nuova esce se trova la vecchia).
    static func riavvia() {
        let aiuto = Process()
        aiuto.executableURL = URL(fileURLWithPath: "/bin/sh")
        aiuto.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                           String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try? aiuto.run()
        // Alla riapertura la finestra torna davanti, dove la persona stava lavorando.
        UserDefaults.standard.set(true, forKey: "riapriFinestra")
        NSApp.terminate(nil)
    }

    /// Toglie a Staysaid tutti i permessi di macOS, come su un Mac che non l'ha mai vista.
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

/// Dove si scrivono i testi delle riunioni; la sceglie l'utente nelle Impostazioni.
enum CartellaTesti {
    private static let chiave = "cartellaTesti"
    /// Chi usava l'app quando si chiamava Vocely tiene la sua cartella; chi arriva ora ne ha una con il nome nuovo.
    static let predefinita: URL = {
        let casa = FileManager.default.homeDirectoryForCurrentUser
        let vecchia = casa.appendingPathComponent("Vocely", isDirectory: true)
        if FileManager.default.fileExists(atPath: vecchia.path) { return vecchia }
        return casa.appendingPathComponent("Staysaid", isDirectory: true)
    }()

    static var url: URL {
        get {
            guard let percorso = UserDefaults.standard.string(forKey: chiave), !percorso.isEmpty else { return predefinita }
            return URL(fileURLWithPath: percorso, isDirectory: true)
        }
        set { UserDefaults.standard.set(newValue.path, forKey: chiave) }
    }
}

/// Le scelte dell'utente sulla dettatura, tenute nelle preferenze.
enum Scelte {
    private static var d: UserDefaults { .standard }

    /// Lingue della dettatura offerte nel menu, con il nome nella lingua stessa.
    static let lingue: [(codice: String, nome: String)] = [
        ("it", "Italiano"), ("en", "English"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
        ("pt", "Português"), ("nl", "Nederlands"), ("pl", "Polski"), ("el", "Ελληνικά"), ("ar", "العربية"),
        ("vi", "Tiếng Việt"), ("zh", "中文"), ("ja", "日本語"), ("ko", "한국어"),
    ]

    /// «auto» oppure un codice. Di base la lingua del Mac, se e' tra quelle offerte.
    static var codiceLingua: String {
        get {
            if let scelta = d.string(forKey: "linguaDettatura") { return scelta }
            let mac = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? ""
            return lingue.contains { $0.codice == mac } ? mac : "auto"
        }
        set { d.set(newValue, forKey: "linguaDettatura") }
    }

    /// Nil: la riconosce il modello.
    static var lingua: String? { codiceLingua == "auto" ? nil : codiceLingua }

    static var stile: Stile {
        get { Stile(rawValue: d.string(forKey: "stileDettatura") ?? "") ?? .pulito }
        set { d.set(newValue.rawValue, forKey: "stileDettatura") }
    }

    /// Identificativo del microfono scelto; nil: quello di sistema.
    static var microfono: String? {
        get { d.string(forKey: "microfono") }
        set { d.set(newValue, forKey: "microfono") }
    }

    /// Secondi di silenzio dopo cui la dettatura si ferma da sola; zero: mai.
    static var secondiSilenzio: Int {
        get { d.object(forKey: "secondiSilenzio") as? Int ?? 60 }
        set { d.set(newValue, forKey: "secondiSilenzio") }
    }

    static var silenzioMassimo: TimeInterval { secondiSilenzio > 0 ? TimeInterval(secondiSilenzio) : 86_400 }

    /// Giorni per cui si tiene l'audio delle dettature; zero: sempre.
    static var giorniAudio: Int {
        get { d.object(forKey: "giorniAudio") as? Int ?? 7 }
        set { d.set(newValue, forKey: "giorniAudio") }
    }

    static var tasto: TastoDettatura {
        get { TastoDettatura(rawValue: d.string(forKey: "tastoDettatura") ?? "") ?? .commandDestro }
        set { d.set(newValue.rawValue, forKey: "tastoDettatura") }
    }

    static var suoni: Bool {
        get { d.bool(forKey: "suoniDettatura") }
        set { d.set(newValue, forKey: "suoniDettatura") }
    }

    /// Riconoscere la stessa voce tra riunioni diverse: spento finche' l'utente non lo accende.
    static var riconosciVoci: Bool {
        get { d.bool(forKey: "riconosciVoci") }
        set { d.set(newValue, forKey: "riconosciVoci") }
    }
}

/// Programmi dove, dopo la dettatura, Voce preme anche Invio.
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

/// Porta il silenzio del registratore al coordinatore, che nasce dopo.
@MainActor
private final class Rimando {
    var silenzio: (() -> Void)?
}

/// Se Voce e' gia' aperta, questa seconda copia esce.
@MainActor
/// Staysaid si chiamava Voce: al primo avvio porta con se' dati e impostazioni di prima.
enum Trasloco {
    private static let vecchioId = "it.gianlucola.voce"
    private static var fatto = false

    static func esegui() {
        guard !fatto else { return }
        fatto = true
        let fm = FileManager.default
        let supporto = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let vecchia = supporto.appendingPathComponent("Voce", isDirectory: true)
        let vecchiTesti = fm.homeDirectoryForCurrentUser.appendingPathComponent("Voce", isDirectory: true)
        let daPortare = fm.fileExists(atPath: vecchia.path) && !fm.fileExists(atPath: Ambiente.cartellaDati.path)
        // La Voce di prima ancora aperta: due app sullo stesso tasto e sugli stessi file.
        if !NSRunningApplication.runningApplications(withBundleIdentifier: vecchioId).isEmpty {
            Ambiente.esciConErrore("Voce è ancora aperta. Esci da Voce (dalla sua icona nella barra dei menu), poi riapri Staysaid.")
        }
        if daPortare {
            do { try fm.moveItem(at: vecchia, to: Ambiente.cartellaDati) } catch {
                Ambiente.esciConErrore("Staysaid non riesce a prendere i dati di Voce da Application Support.")
            }
        }
        let preferenze = UserDefaults.standard
        guard !preferenze.bool(forKey: "traslocoFatto") else { return }
        preferenze.set(true, forKey: "traslocoFatto")
        // I permessi di macOS non passano al nome nuovo: la prova dell'audio va rifatta.
        for (chiave, valore) in preferenze.persistentDomain(forName: vecchioId) ?? [:]
        where chiave != "audioChiamateFunziona" && preferenze.object(forKey: chiave) == nil {
            preferenze.set(valore, forKey: chiave)
        }
        // Chi aveva i testi in ~/Voce li tiene li'.
        if preferenze.string(forKey: "cartellaTesti") == nil, fm.fileExists(atPath: vecchiTesti.path) {
            preferenze.set(vecchiTesti.path, forKey: "cartellaTesti")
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

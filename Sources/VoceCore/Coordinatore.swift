import AppKit
import Foundation
import Observation

/// Tiene il giro di una dettatura: registra, salva, trascrive, inserisce.
/// I comandi (tocco, annulla, silenzio) si elaborano uno alla volta nell'ordine di arrivo;
/// le trascrizioni stanno in una fila separata, così una registrazione nuova parte mentre la precedente si trascrive.
@MainActor @Observable
public final class Coordinatore {
    public private(set) var stato: StatoDettatura = .ferma
    /// Tutte le dettature, dalla piu' recente.
    public private(set) var ultime: [Dettatura] = []
    /// Esito di ogni inserimento, per l'indicatore.
    @ObservationIgnored public var suInserimento: ((EsitoInserimento) -> Void)?
    /// Dettature finite senza testo, per l'indicatore.
    @ObservationIgnored public var suAvviso: ((AvvisoDettatura) -> Void)?
    /// Stile e lingua scelti dall'utente.
    @ObservationIgnored public var opzioni: @MainActor () -> OpzioniDettatura = { OpzioniDettatura(lingua: "it") }

    @ObservationIgnored private let trascrittore: any Trascrittore
    @ObservationIgnored private let registratore: any Registratore
    @ObservationIgnored private let inseritore: any Inseritore
    @ObservationIgnored private let archivio: Archivio
    @ObservationIgnored private let appunti: @MainActor (String) -> Void
    @ObservationIgnored private let invio: InvioDopoDettatura?

    private enum Comando { case tocco(Date), annulla, silenzio, premuto(Date), avviaDaPressione(Date), tenuta, disturbo, ripeti }
    /// Il tasto e' giu' e non si sa ancora se sara' un tocco, una tenuta o una scorciatoia.
    @ObservationIgnored private var pressione: Date?
    /// La registrazione in corso e' partita dalla pressione ancora aperta: il rilascio decide che cosa farne.
    @ObservationIgnored private var avviataDaPressione = false
    /// Tenuto giu' per questo tempo senza altri tasti, il tasto fa partire la registrazione.
    static let attesaPressione: TimeInterval = 0.15
    /// L'ultima dettatura chiusa con il tasto: un secondo tocco entro `doppioTocco` vuol dire «incolla senza Invio».
    @ObservationIgnored private var ultimaFermata: (id: UUID, quando: Date)?
    @ObservationIgnored private var senzaInvio: Set<UUID> = []
    static let doppioTocco: TimeInterval = 0.45
    @ObservationIgnored private var corrente: (id: UUID, inizio: Date, file: URL, punto: PuntoInserimento?)?
    @ObservationIgnored private var inAttesa = 0
    @ObservationIgnored private var errore: String?
    @ObservationIgnored private var codaComandi: Task<Void, Never>?
    @ObservationIgnored private var codaTrascrizioni: Task<Void, Never>?
    /// Voci eliminate dall'utente: una trascrizione in corso non le salva e non le inserisce.
    @ObservationIgnored private var eliminate: Set<UUID> = []

    static let durataMinima: TimeInterval = 0.3

    /// `appunti` serve ai test; se manca si usano gli appunti di sistema.
    public init(trascrittore: any Trascrittore, registratore: any Registratore, inseritore: any Inseritore,
                archivio: Archivio, appunti: (@MainActor (String) -> Void)? = nil, invio: InvioDopoDettatura? = nil) {
        self.invio = invio
        self.trascrittore = trascrittore
        self.registratore = registratore
        self.inseritore = inseritore
        self.archivio = archivio
        self.appunti = appunti ?? { Coordinatore.copiaNegliAppunti($0) }
        Task { await self.ricarica() }
    }

    public static func copiaNegliAppunti(_ testo: String) {
        let p = NSPasteboard.general
        p.clearContents()
        p.setString(testo, forType: .string)
    }

    // MARK: comandi

    public func tocco() { accoda(.tocco(Date())) }
    public func annulla() { accoda(.annulla) }
    /// Rimette l'ultima dettatura riuscita dove sta il cursore: per quando e' finita nel posto sbagliato.
    public func ripeti() { accoda(.ripeti) }
    /// Il tasto e' sceso: se resta giu' si registra finche' lo si tiene.
    public func premuto() { accoda(.premuto(Date())) }
    /// Rilasciato dopo averlo tenuto: la dettatura partita dalla pressione finisce qui.
    public func tenuta() { accoda(.tenuta) }
    /// Era una scorciatoia: la registrazione partita dalla pressione si butta senza dire niente.
    public func disturbo() { accoda(.disturbo) }
    public func silenzioRaggiunto() { accoda(.silenzio) }

    /// Ritrascrive una dettatura dal suo audio e mette il testo negli appunti.
    public func riprova(_ id: UUID) {
        errore = nil
        inAttesa += 1
        aggiornaStato()
        accodaTrascrizione { coordinatore in await coordinatore.ritrascrivi(id) }
    }

    public func elimina(_ id: UUID) async {
        eliminate.insert(id)
        let audio = ultime.first { $0.id == id }?.audio
        try? await archivio.elimina(id)
        if let audio { Self.rimuovi(URL(fileURLWithPath: audio)) }
        await ricarica()
    }

    public func ricarica() async { ultime = await archivio.dettature() }

    /// Aspetta che comandi e trascrizioni in fila siano finiti.
    func attendi() async {
        while true {
            let c = codaComandi, t = codaTrascrizioni
            await c?.value
            await t?.value
            if c == codaComandi && t == codaTrascrizioni { return }
        }
    }

    /// Aspetta solo i comandi in fila, non le trascrizioni.
    func attendiComandi() async {
        while true {
            let c = codaComandi
            await c?.value
            if c == codaComandi { return }
        }
    }

    private func accoda(_ comando: Comando) {
        let precedente = codaComandi
        codaComandi = Task {
            await precedente?.value
            await self.esegui(comando)
        }
    }

    private func accodaTrascrizione(_ lavoro: @escaping @MainActor @Sendable (Coordinatore) async -> Void) {
        let precedente = codaTrascrizioni
        codaTrascrizioni = Task {
            await precedente?.value
            await lavoro(self)
            self.inAttesa -= 1
            self.aggiornaStato()
        }
    }

    private func esegui(_ comando: Comando) async {
        switch comando {
        case .premuto(let quando):
            pressione = quando
            Task {
                try? await Task.sleep(for: .seconds(Self.attesaPressione))
                self.accoda(.avviaDaPressione(quando))
            }
        case .avviaDaPressione(let quando):
            // Solo se il tasto e' ancora giu', non si registra gia' e non e' il secondo tocco di un doppio tocco.
            guard pressione == quando, corrente == nil else { return }
            if let u = ultimaFermata, quando.timeIntervalSince(u.quando) < Self.doppioTocco { return }
            await avviaRegistrazione()
            avviataDaPressione = corrente != nil
        case .tenuta:
            pressione = nil
            guard avviataDaPressione else { return }
            avviataDaPressione = false
            await fermaRegistrazione(tocco: nil)
        case .disturbo:
            pressione = nil
            guard avviataDaPressione else { return }
            avviataDaPressione = false
            await scartaRegistrazione(avvisa: false)
        case .tocco(let quando):
            pressione = nil
            if avviataDaPressione {
                // Tocco breve dopo che la registrazione era gia' partita: resta accesa fino al prossimo tocco.
                avviataDaPressione = false
            } else if corrente != nil {
                await fermaRegistrazione(tocco: quando)
            } else if invio != nil, let u = ultimaFermata, quando.timeIntervalSince(u.quando) < Self.doppioTocco {
                senzaInvio.insert(u.id)
                ultimaFermata = nil
            } else {
                await avviaRegistrazione()
            }
        case .silenzio:
            if corrente != nil {
                avviataDaPressione = false
                suAvviso?(.fermataPerSilenzio)
                await fermaRegistrazione(tocco: nil)
            }
        case .ripeti:
            // Mai sopra una dettatura in corso, e senza Invio: si rimette solo il testo.
            guard corrente == nil, let testo = ultime.first(where: { $0.testo?.isEmpty == false })?.testo else { return }
            let esito = await inseritore.inserisci(testo)
            suInserimento?(esito)
        case .annulla:
            avviataDaPressione = false
            if corrente != nil { await scartaRegistrazione(avvisa: true) }
        }
    }

    // MARK: registrazione

    private func avviaRegistrazione() async {
        let id = UUID()
        let file = await archivio.fileAudio(per: id)
        errore = nil
        do {
            try await registratore.avvia(su: file)
        } catch {
            Self.rimuovi(file)
            self.errore = Self.messaggio(registrazione: error)
            aggiornaStato()
            return
        }
        corrente = (id, Date(), file, invio?.punto())
        aggiornaStato()
    }

    private func fermaRegistrazione(tocco: Date?) async {
        guard let r = corrente else { return }
        corrente = nil
        ultimaFermata = tocco.map { (r.id, $0) }
        let durata: TimeInterval
        do {
            durata = try await registratore.ferma()
        } catch {
            Self.rimuovi(r.file)
            self.errore = "Registrazione non riuscita"
            aggiornaStato()
            return
        }
        guard durata >= Self.durataMinima else {
            Self.rimuovi(r.file)
            aggiornaStato()
            suAvviso?(.troppoCorta)
            return
        }
        // In cronologia con l'audio prima di trascrivere: se qualcosa va storto la voce resta.
        let dettatura = Dettatura(id: r.id, data: r.inizio, durata: durata, audio: r.file.path)
        try? await archivio.salva(dettatura)
        inAttesa += 1
        aggiornaStato()
        await ricarica()
        accodaTrascrizione { coordinatore in await coordinatore.trascrivi(dettatura, punto: r.punto, fermata: tocco) }
    }

    private func scartaRegistrazione(avvisa: Bool) async {
        guard let r = corrente else { return }
        corrente = nil
        _ = try? await registratore.ferma()
        try? await archivio.elimina(r.id)
        Self.rimuovi(r.file)
        aggiornaStato()
        if avvisa { suAvviso?(.annullata) }
    }

    // MARK: trascrizione

    private func trascrivi(_ dettatura: Dettatura, punto: PuntoInserimento?, fermata: Date?) async {
        defer { senzaInvio.remove(dettatura.id) }
        var d = dettatura
        let file = URL(fileURLWithPath: d.audio ?? "")
        do {
            let testo = try await testoPulito(da: file)
            guard !testo.isEmpty else {
                try? await archivio.elimina(d.id)
                Self.rimuovi(file)
                await ricarica()
                suAvviso?(.nessunaParola)
                return
            }
            guard !eliminate.contains(d.id) else { return }
            d.testo = testo
            d.errore = nil
            try? await archivio.salva(d)
            await ricarica()
            // Eliminata mentre si salvava: si toglie di nuovo e non si inserisce.
            guard !eliminate.contains(d.id) else { return await rimuoviEliminata(d.id) }
            let esito = await inseritore.inserisci(testo)
            if let invio {
                // Il programma sotto deve finire di incollare, e il secondo tocco deve avere il tempo di arrivare.
                let attesa = max(0.12, fermata.map { Self.doppioTocco + 0.05 - Date().timeIntervalSince($0) } ?? 0)
                try? await Task.sleep(for: .seconds(attesa))
                await attendiComandi()
                if InvioDopoDettatura.daInviare(inizio: punto, fine: invio.punto(), programmi: invio.programmi(),
                                                saltato: senzaInvio.contains(d.id), esito: esito) {
                    invio.premi()
                }
            }
            suInserimento?(esito)
        } catch {
            guard !eliminate.contains(d.id) else { return }
            let messaggio = Self.messaggio(trascrizione: error)
            d.errore = messaggio
            try? await archivio.salva(d)
            guard !eliminate.contains(d.id) else { return await rimuoviEliminata(d.id) }
            self.errore = messaggio
            await ricarica()
        }
    }

    private func ritrascrivi(_ id: UUID) async {
        guard var d = await archivio.dettature().first(where: { $0.id == id }) else { return }
        guard let audio = d.audio, FileManager.default.fileExists(atPath: audio) else {
            errore = "Audio non piu' disponibile"
            return
        }
        do {
            let testo = try await testoPulito(da: URL(fileURLWithPath: audio))
            guard !eliminate.contains(id) else { return }
            guard !testo.isEmpty else {
                d.errore = "Nessuna parola riconosciuta"
                try? await archivio.salva(d)
                guard !eliminate.contains(id) else { return await rimuoviEliminata(id) }
                errore = "Nessuna parola riconosciuta"
                await ricarica()
                return
            }
            d.testo = testo
            d.errore = nil
            try? await archivio.salva(d)
            guard !eliminate.contains(id) else { return await rimuoviEliminata(id) }
            appunti(testo)
        } catch {
            guard !eliminate.contains(id) else { return }
            let messaggio = Self.messaggio(trascrizione: error)
            d.errore = messaggio
            try? await archivio.salva(d)
            guard !eliminate.contains(id) else { return await rimuoviEliminata(id) }
            errore = messaggio
        }
        await ricarica()
    }

    /// Una voce eliminata durante un salvataggio in corso: la si toglie di nuovo, con il suo audio.
    private func rimuoviEliminata(_ id: UUID) async {
        let audio = await archivio.dettature().first { $0.id == id }?.audio
        try? await archivio.elimina(id)
        if let audio { Self.rimuovi(URL(fileURLWithPath: audio)) }
        await ricarica()
    }

    /// Stile pulito, poi dizionario. Vuoto se non c'e' niente da scrivere.
    private func testoPulito(da file: URL) async throws -> String {
        let scelte = opzioni()
        let grezzo = try await trascrittore.trascrivi(file, stile: scelte.stile, lingua: scelte.lingua)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !grezzo.isEmpty else { return "" }
        return await archivio.dizionario().applica(a: grezzo).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: stato

    private func aggiornaStato() {
        let nuovo: StatoDettatura
        if let r = corrente { nuovo = .registra(inizio: r.inizio) }
        else if inAttesa > 0 { nuovo = .trascrive }
        else if let errore { nuovo = .errore(errore) }
        else { nuovo = .ferma }
        if nuovo != stato { stato = nuovo }
    }

    private nonisolated static func rimuovi(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
    }

    private nonisolated static func messaggio(registrazione errore: any Error) -> String {
        switch errore as? ErroreRegistratore {
        case .permessoNegato?: "Microfono non autorizzato"
        case .nessunMicrofono?: "Nessun microfono"
        default: "Microfono non disponibile"
        }
    }

    private nonisolated static func messaggio(trascrizione errore: any Error) -> String {
        switch errore as? ErroreMotore {
        case .tempoScaduto?: "Il motore non risponde"
        default: "Trascrizione non riuscita"
        }
    }
}

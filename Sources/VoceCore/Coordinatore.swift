import AppKit
import Foundation
import Observation

/// Runs one dictation cycle: record, save, transcribe, insert.
/// Commands (tap, cancel, silence) are processed one at a time in arrival order;
/// transcriptions sit in a separate queue, so a new recording can start while the previous one is transcribed.
@MainActor @Observable
public final class Coordinatore {
    public private(set) var stato: StatoDettatura = .ferma
    /// All dictations, newest first.
    public private(set) var ultime: [Dettatura] = []
    /// Outcome of each insertion, for the indicator.
    @ObservationIgnored public var suInserimento: ((EsitoInserimento) -> Void)?
    /// Dictations that ended with no text, for the indicator.
    @ObservationIgnored public var suAvviso: ((AvvisoDettatura) -> Void)?
    /// Style and language chosen by the user.
    @ObservationIgnored public var opzioni: @MainActor () -> OpzioniDettatura = { OpzioniDettatura(lingua: "it") }

    @ObservationIgnored private let trascrittore: any Trascrittore
    @ObservationIgnored private let registratore: any Registratore
    @ObservationIgnored private let inseritore: any Inseritore
    @ObservationIgnored private let archivio: Archivio
    @ObservationIgnored private let appunti: @MainActor (String) -> Void
    @ObservationIgnored private let invio: InvioDopoDettatura?

    private enum Comando { case tocco(Date), annulla, silenzio, premuto(Date), avviaDaPressione(Date), tenuta, disturbo, ripeti }
    /// The key is down and it's not known yet whether it'll be a tap, a hold or a shortcut.
    @ObservationIgnored private var pressione: Date?
    /// The current recording started from the press still held: the release decides what to do with it.
    @ObservationIgnored private var avviataDaPressione = false
    /// Held down this long with no other keys, the key starts recording.
    static let attesaPressione: TimeInterval = 0.15
    /// The last dictation ended with the key: a second tap within `doppioTocco` means «paste without Return».
    @ObservationIgnored private var ultimaFermata: (id: UUID, quando: Date)?
    @ObservationIgnored private var senzaInvio: Set<UUID> = []
    static let doppioTocco: TimeInterval = 0.45
    @ObservationIgnored private var corrente: (id: UUID, inizio: Date, file: URL, punto: PuntoInserimento?)?
    @ObservationIgnored private var inAttesa = 0
    @ObservationIgnored private var errore: String?
    @ObservationIgnored private var codaComandi: Task<Void, Never>?
    @ObservationIgnored private var codaTrascrizioni: Task<Void, Never>?
    /// Entries deleted by the user: a transcription in progress neither saves nor inserts them.
    @ObservationIgnored private var eliminate: Set<UUID> = []

    static let durataMinima: TimeInterval = 0.3

    /// `appunti` is for tests; if missing, the system clipboard is used.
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

    // MARK: commands

    public func tocco() { accoda(.tocco(Date())) }
    public func annulla() { accoda(.annulla) }
    /// Puts the last successful dictation back at the cursor: for when it ended up in the wrong place.
    public func ripeti() { accoda(.ripeti) }
    /// The key went down: if it stays down, recording lasts as long as it's held.
    public func premuto() { accoda(.premuto(Date())) }
    /// Released after being held: the dictation started by the press ends here.
    public func tenuta() { accoda(.tenuta) }
    /// It was a shortcut: the recording started by the press is silently discarded.
    public func disturbo() { accoda(.disturbo) }
    public func silenzioRaggiunto() { accoda(.silenzio) }

    /// Re-transcribes a dictation from its audio and puts the text on the clipboard.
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

    /// Waits for queued commands and transcriptions to finish.
    func attendi() async {
        while true {
            let c = codaComandi, t = codaTrascrizioni
            await c?.value
            await t?.value
            if c == codaComandi && t == codaTrascrizioni { return }
        }
    }

    /// Waits only for queued commands, not transcriptions.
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
            // Only if the key is still down, not already recording, and not the second tap of a double tap.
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
                // Short tap after recording had already started: it stays on until the next tap.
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
            // Never over a dictation in progress, and without Return: only the text is put back.
            guard corrente == nil, let testo = ultime.first(where: { $0.testo?.isEmpty == false })?.testo else { return }
            let esito = await inseritore.inserisci(testo)
            suInserimento?(esito)
        case .annulla:
            avviataDaPressione = false
            if corrente != nil { await scartaRegistrazione(avvisa: true) }
        }
    }

    // MARK: recording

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
        // Into history with the audio before transcribing: if something goes wrong, the entry stays.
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

    // MARK: transcription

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
            // Deleted while being saved: remove it again and don't insert it.
            guard !eliminate.contains(d.id) else { return await rimuoviEliminata(d.id) }
            let esito = await inseritore.inserisci(testo)
            if let invio {
                // The program underneath must finish pasting, and the second tap needs time to arrive.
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

    /// An entry deleted while a save was in progress: remove it again, along with its audio.
    private func rimuoviEliminata(_ id: UUID) async {
        let audio = await archivio.dettature().first { $0.id == id }?.audio
        try? await archivio.elimina(id)
        if let audio { Self.rimuovi(URL(fileURLWithPath: audio)) }
        await ricarica()
    }

    /// Clean style, then dictionary; a whole dictation that is a key phrase becomes its quick text.
    /// Empty if there's nothing to write.
    private func testoPulito(da file: URL) async throws -> String {
        let scelte = opzioni()
        let grezzo = try await trascrittore.trascrivi(file, stile: scelte.stile, lingua: scelte.lingua)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !grezzo.isEmpty else { return "" }
        let corretto = await archivio.dizionario().applica(a: grezzo).trimmingCharacters(in: .whitespacesAndNewlines)
        // The key phrase may be what was heard or what the dictionary turns it into.
        let rapidi = await archivio.testiRapidi()
        return TestiRapidi.espandi(grezzo, con: rapidi) ?? TestiRapidi.espandi(corretto, con: rapidi) ?? corretto
    }

    // MARK: state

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

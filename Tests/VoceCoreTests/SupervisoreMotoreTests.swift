import Foundation
import Testing
@testable import VoceCore

/// Fake engine: `/bin/sh -c '<script>'`. Each test has its own folder for markers and counters.
struct SupervisoreMotoreTests {
    let cartella: URL

    init() throws {
        cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voce-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
    }

    // MARK: - Helpers

    /// Reads the request id from the line `$l`.
    static let leggiId = #"id=$(printf '%s' "$l" | sed 's/.*"id":"\([^"]*\)".*/\1/')"#
    /// Answers each line with the text in `$T`.
    static let eco = #"while read -r l; do \#(leggiId); printf '{"id":"%s","testo":"%s","millisecondi":1}\n' "$id" "$T"; done"#

    func percorso(_ nome: String) -> String { cartella.appendingPathComponent(nome).path }

    func wav(_ nome: String = "a.wav", byte: Int = 44) throws -> URL {
        let url = cartella.appendingPathComponent(nome)
        try Data(count: byte).write(to: url)
        return url
    }

    func motore(_ script: String, margine: Duration = .seconds(5), inattivita: Duration = .seconds(600)) -> SupervisoreMotore {
        SupervisoreMotore(eseguibile: URL(fileURLWithPath: "/bin/sh"), argomenti: ["-c", script], margine: margine, inattivita: inattivita)
    }

    /// How many times the engine started: the script writes a line to `avvii` on every start.
    var contaAvvii: String { #"echo x >> "\#(percorso("avvii"))"; "# }
    func avvii() -> Int {
        ((try? String(contentsOfFile: percorso("avvii"), encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    func pid(_ nome: String) throws -> pid_t {
        let s = try String(contentsOfFile: percorso(nome), encoding: .utf8)
        return try #require(pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// Waits for the process to disappear (killed and reaped), five seconds at most.
    func morto(_ pid: pid_t) async -> Bool {
        for _ in 0..<50 {
            if kill(pid, 0) != 0 { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    // MARK: - Cases

    @Test func rispostaNormale() async throws {
        let s = motore("T=ciao; " + Self.eco)
        let testo = try await s.trascrivi(try wav(), stile: .pulito)
        #expect(testo == "ciao")
        await s.chiudi()
    }

    @Test func muoreAlPrimoGiroERispondeAlSecondo() async throws {
        let segno = percorso("segno")
        let s = motore(contaAvvii + #"if [ -e "\#(segno)" ]; then T=secondo; \#(Self.eco); else touch "\#(segno)"; read -r l; exit 1; fi"#)
        let testo = try await s.trascrivi(try wav(), stile: .fedele)
        #expect(testo == "secondo")
        #expect(avvii() == 2)
        await s.chiudi()
    }

    @Test func processoMutoScadeEVieneUcciso() async throws {
        let segno = percorso("segno"), primo = percorso("primo")
        let s = motore(
            #"if [ -e "\#(segno)" ]; then T=dopo; \#(Self.eco); else touch "\#(segno)"; echo $$ > "\#(primo)"; exec sleep 30; fi"#,
            margine: .milliseconds(300))
        let inizio = ContinuousClock.now
        let testo = try await s.trascrivi(try wav(), stile: .pulito)
        #expect(testo == "dopo")
        #expect(ContinuousClock.now - inizio < .seconds(5))
        let ucciso = try pid("primo")
        #expect(await morto(ucciso))
        await s.chiudi()
    }

    @Test func dueScadenzeDannoTempoScaduto() async throws {
        let s = motore(contaAvvii + "exec sleep 30", margine: .milliseconds(200))
        await #expect(throws: ErroreMotore.tempoScaduto) { try await s.trascrivi(try wav(), stile: .pulito) }
        #expect(avvii() == 2)
        await s.chiudi()
    }

    @Test func dueMortiDannoTerminato() async throws {
        let s = motore(contaAvvii + "read -r l; exit 1")
        await #expect(throws: ErroreMotore.terminato) { try await s.trascrivi(try wav(), stile: .pulito) }
        #expect(avvii() == 2)
        await s.chiudi()
    }

    @Test func eseguibileInesistenteDaTerminato() async throws {
        let s = SupervisoreMotore(eseguibile: URL(fileURLWithPath: percorso("non-esiste")), argomenti: [])
        await #expect(throws: ErroreMotore.terminato) { try await s.trascrivi(try wav(), stile: .pulito) }
    }

    @Test func rigaRottaEIdDiversoSiIgnorano() async throws {
        let s = motore(#"while read -r l; do \#(Self.leggiId); echo 'non json {'; printf '{"id":"00000000-0000-0000-0000-000000000000","testo":"sbagliato","millisecondi":1}\n'; printf '{"id":"%s","testo":"giusto","millisecondi":1}\n' "$id"; done"#)
        let testo = try await s.trascrivi(try wav(), stile: .pulito)
        #expect(testo == "giusto")
        await s.chiudi()
    }

    @Test func dueRichiesteInParalleloRicevonoLaLoro() async throws {
        // Answers with the audio path as it arrives (already JSON escaped), after a short wait.
        let s = motore(contaAvvii + #"while read -r l; do \#(Self.leggiId); a=$(printf '%s' "$l" | sed 's/.*"audio":"\([^"]*\)".*/\1/'); sleep 0.2; printf '{"id":"%s","testo":"%s","millisecondi":1}\n' "$id" "$a"; done"#)
        let a = try wav("a.wav"), b = try wav("b.wav"), c = try wav("c.wav")
        async let ta = s.trascrivi(a, stile: .pulito)
        async let tb = s.trascrivi(b, stile: .fedele)
        async let tc = s.trascrivi(c, stile: .pulito)
        let (ra, rb, rc) = try await (ta, tb, tc)
        #expect(ra == a.path)
        #expect(rb == b.path)
        #expect(rc == c.path)
        #expect(avvii() == 1)
        await s.chiudi()
    }

    @Test func erroreNonFaRiprovare() async throws {
        let s = motore(contaAvvii + #"while read -r l; do \#(Self.leggiId); printf '{"id":"%s","errore":"rotto","millisecondi":1}\n' "$id"; done"#)
        await #expect(throws: ErroreMotore.rifiutata("rotto")) { try await s.trascrivi(try wav(), stile: .pulito) }
        #expect(avvii() == 1)
        await s.chiudi()
    }

    @Test func inattivitaChiudeEPoiRiparte() async throws {
        let s = motore(contaAvvii + "T=$$; " + Self.eco, inattivita: .milliseconds(400))
        let audio = try wav()
        let primo = try await s.trascrivi(audio, stile: .pulito)
        let ancora = try await s.trascrivi(audio, stile: .pulito)
        #expect(primo == ancora)
        try await Task.sleep(for: .milliseconds(1200))
        let vecchio = try #require(pid_t(primo))
        #expect(await morto(vecchio))
        let dopo = try await s.trascrivi(audio, stile: .pulito)
        #expect(dopo != primo)
        #expect(avvii() == 2)
        await s.chiudi()
    }

    @Test func rilasciaChiudeIlMotoreFermoEPoiRiparte() async throws {
        let s = motore(contaAvvii + "T=$$; " + Self.eco)
        let audio = try wav()
        let primo = try await s.trascrivi(audio, stile: .pulito)
        await s.rilascia()
        #expect(await morto(try #require(pid_t(primo))))
        let dopo = try await s.trascrivi(audio, stile: .pulito)
        #expect(dopo != primo)
        #expect(avvii() == 2)
        await s.chiudi()
    }

    @Test func rilasciaNonToccaUnaRichiestaInCorso() async throws {
        // The engine answers after half a second: the release arrives in the middle.
        let lento = #"while read -r l; do \#(Self.leggiId); sleep 0.5; printf '{"id":"%s","testo":"%s","millisecondi":1}\n' "$id" "$$"; done"#
        let s = motore(contaAvvii + lento)
        let audio = try wav()
        async let risposta = s.trascrivi(audio, stile: .pulito)
        try await Task.sleep(for: .milliseconds(200))
        await s.rilascia()
        let primo = try await risposta
        let ancora = try await s.trascrivi(audio, stile: .pulito)
        #expect(primo == ancora)
        #expect(avvii() == 1)
        await s.chiudi()
    }

    @Test func memoriaScarsaAccorciaLAttesa() async throws {
        let s = SupervisoreMotore(eseguibile: URL(fileURLWithPath: "/bin/sh"), argomentiAllAvvio: { [script = contaAvvii + "T=$$; " + Self.eco] in ["-c", script] },
                                  margine: .seconds(5), attesaInattivita: { .seconds(600) }, inattivitaSottoPressione: .milliseconds(300))
        let audio = try wav()
        let primo = try await s.trascrivi(audio, stile: .pulito)
        // Pressure arrives while the engine is idle: the running timer is replaced by the short one.
        await s.memoria(scarsa: true)
        #expect(await morto(try #require(pid_t(primo))))
        // Still under pressure: the next engine leaves soon after its answer.
        let secondo = try await s.trascrivi(audio, stile: .pulito)
        #expect(await morto(try #require(pid_t(secondo))))
        // Pressure over: the engine stays.
        await s.memoria(scarsa: false)
        let terzo = try await s.trascrivi(audio, stile: .pulito)
        try await Task.sleep(for: .milliseconds(900))
        #expect(kill(try #require(pid_t(terzo)), 0) == 0)
        #expect(avvii() == 3)
        await s.chiudi()
    }

    @Test func trattenutoNonEsceNeDaSoloNeSuRichiesta() async throws {
        let s = motore(contaAvvii + "T=$$; " + Self.eco, inattivita: .milliseconds(300))
        let audio = try wav()
        await s.trattieni(true)
        let primo = try await s.trascrivi(audio, stile: .pulito)
        await s.rilascia()
        await s.memoria(scarsa: true)
        try await Task.sleep(for: .milliseconds(900))
        #expect(kill(try #require(pid_t(primo)), 0) == 0)
        // Let go: the idle time starts again and the engine leaves.
        await s.trattieni(false)
        #expect(await morto(try #require(pid_t(primo))))
        #expect(avvii() == 1)
        await s.chiudi()
    }

    @Test func rilasciaConRiposoAspettaCheSiaFermoDaUnPo() async throws {
        let s = motore(contaAvvii + "T=$$; " + Self.eco)
        let audio = try wav()
        let primo = try await s.trascrivi(audio, stile: .pulito)
        // Just finished: a neighbour asking with a rest time gets nothing.
        await s.rilascia(seFermoDa: .milliseconds(600))
        try await Task.sleep(for: .milliseconds(200))
        #expect(kill(try #require(pid_t(primo)), 0) == 0)
        try await Task.sleep(for: .milliseconds(600))
        await s.rilascia(seFermoDa: .milliseconds(600))
        #expect(await morto(try #require(pid_t(primo))))
        await s.chiudi()
    }

    @Test func attesaLettaAOgniGiro() async throws {
        let attesa = Attesa(.seconds(600))
        let s = SupervisoreMotore(eseguibile: URL(fileURLWithPath: "/bin/sh"), argomentiAllAvvio: { [script = contaAvvii + "T=$$; " + Self.eco] in ["-c", script] },
                                  margine: .seconds(5), attesaInattivita: { attesa.valore })
        let audio = try wav()
        let primo = try await s.trascrivi(audio, stile: .pulito)
        attesa.valore = .milliseconds(300)
        // The new value applies from the next request on.
        let ancora = try await s.trascrivi(audio, stile: .pulito)
        #expect(ancora == primo)
        #expect(await morto(try #require(pid_t(primo))))
        await s.chiudi()
    }

    @Test func primaDiUnAvvioChiamaIlVicino() async throws {
        let a = motore(contaAvvii + "T=$$; " + Self.eco)
        let b = SupervisoreMotore(eseguibile: URL(fileURLWithPath: "/bin/sh"), argomenti: ["-c", "T=$$; " + Self.eco], margine: .seconds(5))
        await b.quandoAvvia { [weak a] in await a?.rilascia() }
        let audio = try wav()
        let primo = try await a.trascrivi(audio, stile: .pulito)
        // B starts its process: A, idle, gives its copy back first.
        let altro = try await b.trascrivi(audio, stile: .pulito)
        #expect(await morto(try #require(pid_t(primo))))
        // B is already running: a second request releases nobody.
        let dopo = try await a.trascrivi(audio, stile: .pulito)
        _ = try await b.trascrivi(audio, stile: .pulito)
        #expect(kill(try #require(pid_t(dopo)), 0) == 0)
        #expect(kill(try #require(pid_t(altro)), 0) == 0)
        await a.chiudi()
        await b.chiudi()
    }

    @Test func chiudiFaFallireLeRichiesteInAttesa() async throws {
        let s = motore(contaAvvii + "exec sleep 30", margine: .seconds(30))
        let audio = try wav()
        let prima = Task { try await s.trascrivi(audio, stile: .pulito) }
        let seconda = Task { try await s.trascrivi(audio, stile: .pulito) }
        try await Task.sleep(for: .milliseconds(500))
        let inizio = ContinuousClock.now
        await s.chiudi()
        await #expect(throws: ErroreMotore.terminato) { try await prima.value }
        await #expect(throws: ErroreMotore.terminato) { try await seconda.value }
        #expect(ContinuousClock.now - inizio < .seconds(3))
        #expect(avvii() == 1)
    }

    // MARK: - Words and turns

    static let rispostaParole = #"printf '{"id":"%s","parole":[{"inizio":1.5,"fine":2,"testo":"ciao"},{"inizio":2,"fine":2.5,"testo":"mondo"}],"millisecondi":1}\n' "$id""#
    static let rispostaTurni = #"printf '{"id":"%s","turni":[{"inizio":0,"fine":3,"persona":0},{"inizio":3,"fine":5,"persona":1}],"millisecondi":1}\n' "$id""#

    @Test func paroleRestituite() async throws {
        let s = motore(#"while read -r l; do \#(Self.leggiId); \#(Self.rispostaParole); done"#)
        let parole = try await s.parole(try wav())
        #expect(parole == [Parola(inizio: 1.5, fine: 2, testo: "ciao"), Parola(inizio: 2, fine: 2.5, testo: "mondo")])
        await s.chiudi()
    }

    @Test func turniRestituiti() async throws {
        let s = motore(#"while read -r l; do \#(Self.leggiId); \#(Self.rispostaTurni); done"#)
        let turni = try await s.turni(try wav())
        #expect(turni == [Turno(inizio: 0, fine: 3, persona: 0), Turno(inizio: 3, fine: 5, persona: 1)])
        await s.chiudi()
    }

    @Test func ilCompitoArrivaAlMotore() async throws {
        // Answers with words only if the line carries `compito: parole`, with turns only for `turni`.
        let s = motore(#"""
        while read -r l; do \#(Self.leggiId)
          case "$l" in
            *'"compito":"parole"'*) \#(Self.rispostaParole) ;;
            *'"compito":"turni"'*) \#(Self.rispostaTurni) ;;
            *) printf '{"id":"%s","errore":"compito mancante","millisecondi":1}\n' "$id" ;;
          esac
        done
        """#)
        let audio = try wav()
        let parole = try await s.parole(audio)
        let turni = try await s.turni(audio)
        #expect(parole.count == 2)
        #expect(turni.count == 2)
        await s.chiudi()
    }

    @Test func rispostaSenzaIlCampoAtteso() async throws {
        // The engine answers with `testo` only: for words and turns that is a rejected answer, with no retry.
        let s = motore(contaAvvii + "T=ciao; " + Self.eco)
        await #expect(throws: ErroreMotore.rifiutata("risposta senza parole")) { try await s.parole(try wav()) }
        await #expect(throws: ErroreMotore.rifiutata("risposta senza turni")) { try await s.turni(try wav()) }
        #expect(avvii() == 1)
        await s.chiudi()
    }

    @Test func paroleErroreDelMotoreERifiutata() async throws {
        let s = motore(#"while read -r l; do \#(Self.leggiId); printf '{"id":"%s","errore":"modello dei parlanti mancante","millisecondi":1}\n' "$id"; done"#)
        await #expect(throws: ErroreMotore.rifiutata("modello dei parlanti mancante")) { try await s.turni(try wav()) }
        await s.chiudi()
    }

    @Test func paroleConMotoreUccisoAMetaRiprova() async throws {
        let segno = percorso("segno")
        let s = motore(contaAvvii + #"if [ -e "\#(segno)" ]; then while read -r l; do \#(Self.leggiId); \#(Self.rispostaParole); done; else touch "\#(segno)"; read -r l; exit 1; fi"#)
        let parole = try await s.parole(try wav())
        #expect(parole.count == 2)
        #expect(avvii() == 2)
        await s.chiudi()
    }

    @Test func turniConMotoreUccisoAMetaRiprova() async throws {
        let segno = percorso("segno")
        let s = motore(contaAvvii + #"if [ -e "\#(segno)" ]; then while read -r l; do \#(Self.leggiId); \#(Self.rispostaTurni); done; else touch "\#(segno)"; read -r l; exit 1; fi"#)
        let turni = try await s.turni(try wav())
        #expect(turni.count == 2)
        #expect(avvii() == 2)
        await s.chiudi()
    }

    @Test func paroleMuteScadonoConIlMargineLungo() async throws {
        let s = SupervisoreMotore(eseguibile: URL(fileURLWithPath: "/bin/sh"), argomenti: ["-c", contaAvvii + "exec sleep 30"],
                                  margine: .seconds(30), margineLungo: .milliseconds(200))
        await #expect(throws: ErroreMotore.tempoScaduto) { try await s.parole(try wav()) }
        #expect(avvii() == 2)
        await s.chiudi()
    }

    // MARK: - Encoding

    @Test func richiestaSenzaCompitoSiDecodificaAncora() throws {
        let json = #"{"id":"8D0C5D2E-3A64-4E0B-9A7C-0B6B4E8F1A11","audio":"/tmp/a.wav","stile":"pulito"}"#
        let r = try JSONDecoder().decode(Richiesta.self, from: Data(json.utf8))
        #expect(r.compito == nil)
        #expect(r.stile == .pulito)
    }

    @Test func richiestaConCompitoFaIlGiroDiCodifica() throws {
        let r = Richiesta(audio: "/tmp/a.wav", stile: .fedele, compito: .parole)
        let indietro = try JSONDecoder().decode(Richiesta.self, from: try JSONEncoder().encode(r))
        #expect(indietro.compito == .parole)
        #expect(indietro.id == r.id)
    }

    @Test func rispostaConParoleETurniSiDecodifica() throws {
        let json = #"{"id":"8D0C5D2E-3A64-4E0B-9A7C-0B6B4E8F1A11","parole":[{"inizio":0,"fine":1,"testo":"a"}],"turni":[{"inizio":0,"fine":1,"persona":2}],"millisecondi":3}"#
        let r = try JSONDecoder().decode(Risposta.self, from: Data(json.utf8))
        #expect(r.testo == nil)
        #expect(r.parole == [Parola(inizio: 0, fine: 1, testo: "a")])
        #expect(r.turni == [Turno(inizio: 0, fine: 1, persona: 2)])
    }

    @Test func durataDallaDimensione() throws {
        #expect(SupervisoreMotore.durata(try wav("vuoto.wav", byte: 0)) == .zero)
        #expect(SupervisoreMotore.durata(try wav("un-secondo.wav", byte: 44 + 32000)) == .seconds(1))
    }
}

/// A value the test changes while the supervisor reads it.
private final class Attesa: @unchecked Sendable {
    private let lock = NSLock()
    private var d: Duration
    init(_ d: Duration) { self.d = d }
    var valore: Duration {
        get { lock.withLock { d } }
        set { lock.withLock { d = newValue } }
    }
}

import Foundation
import Testing
@testable import VoceCore

/// Motore finto: `/bin/sh -c '<script>'`. Ogni test ha la sua cartella per segni e contatori.
struct SupervisoreMotoreTests {
    let cartella: URL

    init() throws {
        cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voce-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
    }

    // MARK: - Aiuti

    /// Legge l'id della richiesta dalla riga `$l`.
    static let leggiId = #"id=$(printf '%s' "$l" | sed 's/.*"id":"\([^"]*\)".*/\1/')"#
    /// Risponde a ogni riga con il testo in `$T`.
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

    /// Quante volte il motore è partito: lo script scrive una riga in `avvii` a ogni avvio.
    var contaAvvii: String { #"echo x >> "\#(percorso("avvii"))"; "# }
    func avvii() -> Int {
        ((try? String(contentsOfFile: percorso("avvii"), encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    func pid(_ nome: String) throws -> pid_t {
        let s = try String(contentsOfFile: percorso(nome), encoding: .utf8)
        return try #require(pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// Aspetta che il processo sparisca (ucciso e raccolto), al massimo cinque secondi.
    func morto(_ pid: pid_t) async -> Bool {
        for _ in 0..<50 {
            if kill(pid, 0) != 0 { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    // MARK: - Casi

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
        // Risponde con il percorso dell'audio così come arriva (già con l'escape JSON), dopo una breve attesa.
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

    // MARK: - Parole e turni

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
        // Risponde con le parole solo se la riga porta `compito: parole`, con i turni solo per `turni`.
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
        // Il motore risponde solo con `testo`: per parole e turni è una risposta rifiutata, senza nuovo tentativo.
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

    // MARK: - Codifica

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

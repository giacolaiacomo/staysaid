import Foundation
import Testing
@testable import VoceCore

private func w(_ testo: String, _ inizio: Double, _ durata: Double = 0.3) -> Parola {
    Parola(inizio: inizio, fine: inizio + durata, testo: testo)
}

private let utc = TimeZone(identifier: "UTC")!

private func data(_ ora: Int, _ minuto: Int) -> Date {
    var calendario = Calendar(identifier: .gregorian)
    calendario.timeZone = utc
    return calendario.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: ora, minute: minuto))!
}

/// `n` microphone words in sequence and, among the others, the first `k` repeated `scarto` seconds later.
private func gruppo(parole n: Int, uguali k: Int, scarto: Double = 0.5) -> (tu: [Parola], altri: [Parola]) {
    let tu = (0..<n).map { w("t\($0)", 10 + 0.4 * Double($0)) }
    let altri = (0..<k).map { w("t\($0)", 10 + scarto + 0.4 * Double($0)) }
    return (tu, altri)
}

private func conTu(_ r: [Battuta]) -> Bool { r.contains { $0.parlante == .tu } }

@Suite("ComponiRiunione: battute")
struct ComponiRiunioneBattuteTests {
    // MARK: echo

    @Test func ecoDiTreParoleConSettantaPerCentoSiScarta() {
        // 7 out of 10 = 70%: echo.
        let (tu, altri) = gruppo(parole: 10, uguali: 7)
        #expect(!conTu(ComponiRiunione.battute(tu: tu, altri: altri, turni: nil)))
    }

    @Test func ecoSottoIlSettantaPerCentoResta() {
        // 6 out of 10 = 60%.
        let (tu, altri) = gruppo(parole: 10, uguali: 6)
        #expect(conTu(ComponiRiunione.battute(tu: tu, altri: altri, turni: nil)))
        // 9 out of 13 = 69.2%.
        let (tu2, altri2) = gruppo(parole: 13, uguali: 9)
        #expect(conTu(ComponiRiunione.battute(tu: tu2, altri: altri2, turni: nil)))
        // 10 out of 13 = 76.9%.
        let (tu3, altri3) = gruppo(parole: 13, uguali: 10)
        #expect(!conTu(ComponiRiunione.battute(tu: tu3, altri: altri3, turni: nil)))
    }

    @Test func ecoConDueSuTreResta() {
        let (tu, altri) = gruppo(parole: 3, uguali: 2)
        #expect(conTu(ComponiRiunione.battute(tu: tu, altri: altri, turni: nil)))
    }

    @Test func ecoDiUnaODueParoleServonoTuttoUgualiEntroQuattroDecimi() {
        let tu = [w("ciao", 10), w("tutti", 10.4)]
        // Within 0.4 s: echo.
        let vicini = [w("ciao", 10.3), w("tutti", 10.7)]
        #expect(!conTu(ComponiRiunione.battute(tu: tu, altri: vicini, turni: nil)))
        // At 0.8 s: two words are not enough.
        let lontani = [w("ciao", 10.8), w("tutti", 11.2)]
        #expect(conTu(ComponiRiunione.battute(tu: tu, altri: lontani, turni: nil)))
        // Only one match out of two: stays.
        let meta = [w("ciao", 10.3), w("altro", 10.7)]
        #expect(conTu(ComponiRiunione.battute(tu: tu, altri: meta, turni: nil)))
        // A single word, identical and close: echo.
        #expect(!conTu(ComponiRiunione.battute(tu: [w("ciao", 10)], altri: [w("Ciao,", 10.2)], turni: nil)))
    }

    @Test func conTreParoleLaFinestraEDiUnVirgolaDue() {
        // Same distance (0.8 s) that isn't enough with two words: it is with three.
        let tu = [w("uno", 10), w("due", 10.4), w("tre", 10.8)]
        let altri = [w("uno", 10.8), w("due", 11.2), w("tre", 11.6)]
        #expect(!conTu(ComponiRiunione.battute(tu: tu, altri: altri, turni: nil)))
        // Beyond 1.2 s it's no longer echo.
        let lontani = [w("uno", 12), w("due", 12.4), w("tre", 12.8)]
        #expect(conTu(ComponiRiunione.battute(tu: tu, altri: lontani, turni: nil)))
    }

    @Test func unaPausaDiOltreUnSecondoDividiIGruppi() {
        let tu = [w("ciao", 10), w("bene", 12), w("grazie", 12.4), w("davvero", 12.8)]
        let altri = [w("ciao", 10.1)]
        let r = ComponiRiunione.battute(tu: tu, altri: altri, turni: nil).filter { $0.parlante == .tu }
        #expect(r.map(\.testo) == ["bene grazie davvero"])
    }

    // MARK: speakers

    @Test func personeNumerateNellOrdineInCuiParlano() {
        let turni = [Turno(inizio: 0, fine: 5, persona: 3), Turno(inizio: 5, fine: 10, persona: 7)]
        let r = ComponiRiunione.battute(tu: [], altri: [w("a", 1), w("b", 6)], turni: turni)
        #expect(r.map(\.parlante) == [.persona(1), .persona(2)])
        #expect(r.map(\.testo) == ["a", "b"])
    }

    @Test func turniNilOVuotiDannoAltri() {
        let altri = [w("a", 1), w("b", 6)]
        #expect(ComponiRiunione.battute(tu: [], altri: altri, turni: nil).map(\.parlante) == [.altri, .altri])
        #expect(ComponiRiunione.battute(tu: [], altri: altri, turni: []).map(\.parlante) == [.altri, .altri])
    }

    @Test func puntoMedioConTolleranzaDiTreDecimi() {
        let turni = [Turno(inizio: 0, fine: 2, persona: 1), Turno(inizio: 2, fine: 5, persona: 0)]
        // Midpoint 5.25: within the tolerance of the second turn.
        let dentro = ComponiRiunione.battute(tu: [], altri: [w("a", 1), w("b", 5.1)], turni: turni)
        #expect(dentro.map(\.parlante) == [.persona(1), .persona(2)])
        // Midpoint 5.35: outside, takes the previous word's speaker.
        let fuori = ComponiRiunione.battute(tu: [], altri: [w("a", 1), w("b", 5.2)], turni: turni)
        #expect(fuori.map(\.parlante) == [.persona(1), .persona(1)])
    }

    @Test func conPiuTurniVinceIlCentroPiuVicino() {
        let turni = [Turno(inizio: 0, fine: 10, persona: 0), Turno(inizio: 4, fine: 8, persona: 1)]
        // Midpoints 4.5 (centers 5 and 6) and 7 (centers 5 and 6).
        let r = ComponiRiunione.battute(tu: [], altri: [w("uno", 4.35), w("due", 6.85)], turni: turni)
        #expect(r.map(\.parlante) == [.persona(1), .persona(2)])
    }

    @Test func senzaTurnoVaAllaPersonaPrecedenteOAllaSuccessiva() {
        let turni = [Turno(inizio: 10, fine: 20, persona: 0), Turno(inizio: 30, fine: 40, persona: 1)]
        let altri = [w("x", 1), w("y", 12), w("z", 22), w("k", 32)]
        let r = ComponiRiunione.battute(tu: [], altri: altri, turni: turni)
        // x has nothing before it: takes the next one; z takes the previous one.
        #expect(r.map(\.parlante) == [.persona(1), .persona(1), .persona(1), .persona(2)])
    }

    @Test func fantasmaSottoCinqueSecondiESottoIlDuePerCentoSiToglie() {
        let turni = [
            Turno(inizio: 0, fine: 300, persona: 0),
            Turno(inizio: 300, fine: 450, persona: 1),
            Turno(inizio: 450, fine: 454.9, persona: 2),
        ]
        let altri = [w("a", 100), w("b", 350), w("c", 452)]
        let r = ComponiRiunione.battute(tu: [], altri: altri, turni: turni)
        // The third speaker disappears: c goes to the previous one.
        #expect(r.map(\.parlante) == [.persona(1), .persona(2), .persona(2)])
    }

    @Test func fantasmaConCinqueSecondiEsattiResta() {
        let turni = [
            Turno(inizio: 0, fine: 300, persona: 0),
            Turno(inizio: 300, fine: 450, persona: 1),
            Turno(inizio: 450, fine: 455, persona: 2),
        ]
        let r = ComponiRiunione.battute(tu: [], altri: [w("a", 100), w("b", 350), w("c", 452)], turni: turni)
        #expect(r.map(\.parlante) == [.persona(1), .persona(2), .persona(3)])
    }

    @Test func fantasmaSopraIlDuePerCentoResta() {
        // 4 s out of 154 = 2.6%: under 5 s but not under 2%.
        let turni = [
            Turno(inizio: 0, fine: 100, persona: 0),
            Turno(inizio: 100, fine: 150, persona: 1),
            Turno(inizio: 150, fine: 154, persona: 2),
        ]
        let r = ComponiRiunione.battute(tu: [], altri: [w("a", 50), w("b", 120), w("c", 152)], turni: turni)
        #expect(r.map(\.parlante) == [.persona(1), .persona(2), .persona(3)])
    }

    @Test func fantasmaNonSiTogliSeRestaUnaPersonaSola() {
        let turni = [Turno(inizio: 0, fine: 300, persona: 0), Turno(inizio: 300, fine: 302, persona: 1)]
        let r = ComponiRiunione.battute(tu: [], altri: [w("a", 100), w("b", 301)], turni: turni)
        #expect(r.map(\.parlante) == [.persona(1), .persona(2)])
    }

    // MARK: flicker

    private var turniSfarfallio: [Turno] {
        [
            Turno(inizio: 9.9, fine: 10.2, persona: 0),
            Turno(inizio: 10.2, fine: 10.8, persona: 1),
            Turno(inizio: 10.8, fine: 11.1, persona: 0),
            Turno(inizio: 100, fine: 200, persona: 0),
            Turno(inizio: 300, fine: 400, persona: 1),
        ]
    }

    @Test func unaParolaDiBInMezzoAParoleDiATornaAdA() {
        let altri = [w("x", 10.0, 0.1), w("y", 10.3), w("z", 10.8, 0.2)]
        let r = ComponiRiunione.battute(tu: [], altri: altri, turni: turniSfarfallio)
        #expect(r.map(\.parlante) == [.persona(1)])
        #expect(r.map(\.testo) == ["x y z"])
    }

    /// Words every 0.4 s from zero; the speaker changes before word `cambio`.
    private func cambio(_ testi: [String], primaDi cambio: Int) -> [String] {
        let altri = testi.enumerated().map { w($1, 0.4 * Double($0)) }
        let taglio = 0.4 * Double(cambio) - 0.05
        let turni = [Turno(inizio: 0, fine: taglio, persona: 0), Turno(inizio: taglio, fine: 60, persona: 1)]
        return ComponiRiunione.battute(tu: [], altri: altri, turni: turni).map(\.testo)
    }

    @Test func ilCambioTornaAllInizioDellaFrase() {
        #expect(cambio(["Non", "ti", "sentiamo.", "Ah,", "scusa", "ero", "in", "muto", "prima."], primaDi: 4)
                == ["Non ti sentiamo.", "Ah, scusa ero in muto prima."])
    }

    @Test func ilCambioVaAllaFineDellaFrase() {
        #expect(cambio(["Ti", "do", "io", "qualche", "aggiunta.", "Un'ultima", "cosa", "breve."], primaDi: 4)
                == ["Ti do io qualche aggiunta.", "Un'ultima cosa breve."])
    }

    @Test func ilCambioRestaSeLaFraseELontana() {
        // Seven words each: neither is a fragment to merge back.
        #expect(cambio(["a", "b", "c", "d", "e", "f", "g", "h", "i", "l", "m", "n", "o", "p."], primaDi: 7)
                == ["a b c d e f g", "h i l m n o p."])
    }

    @Test func ilCambioRestaSeCEUnaPausa() {
        let altri = [w("Ciao.", 0), w("Ma", 0.4), w("senti", 1.4), w("una", 1.8), w("cosa", 2.2), w("bella.", 2.6)]
        let turni = [Turno(inizio: 0, fine: 1, persona: 0), Turno(inizio: 1.1, fine: 60, persona: 1)]
        #expect(ComponiRiunione.battute(tu: [], altri: altri, turni: turni).map(\.testo) == ["Ciao. Ma", "senti una cosa bella."])
    }

    @Test func ecoConParolaColTrattinoSiScarta() {
        let tu = [w("bilateral", 10), w("non", 10.4), w("disclosure", 10.8), w("agreement.", 11.2)]
        let altri = [w("bilateral", 10), w("non-disclosure", 10.4, 0.7), w("agreement,", 11.2)]
        #expect(!conTu(ComponiRiunione.battute(tu: tu, altri: altri, turni: nil)))
    }

    @Test func conPausaDaTreDecimiInSuLaParolaDiBResta() {
        // 0.375 s pass from x to y: over 0.3 s, so not flicker. «Y» and «Z» are capitalized: they don't continue a sentence.
        let altri = [w("x", 10.0, 0.125), w("Y", 10.5, 0.1), w("Z", 10.7, 0.1)]
        let turni = [
            Turno(inizio: 9.9, fine: 10.2, persona: 0),
            Turno(inizio: 10.4, fine: 10.65, persona: 1),
            Turno(inizio: 10.65, fine: 10.9, persona: 0),
            Turno(inizio: 100, fine: 200, persona: 0),
            Turno(inizio: 300, fine: 400, persona: 1),
        ]
        let r = ComponiRiunione.battute(tu: [], altri: altri, turni: turni)
        #expect(r.map(\.parlante) == [.persona(1), .persona(2), .persona(1)])
    }

    // MARK: sentence fragments

    /// Words every 0.4 s from zero, each from the given speaker.
    private func persone(_ parole: [(String, Int)]) -> [Battuta] {
        let altri = parole.enumerated().map { w($1.0, 0.4 * Double($0)) }
        var turni: [Turno] = []
        for (i, (_, p)) in parole.enumerated() {
            let inizio = 0.4 * Double(i) - 0.05
            if let u = turni.last, u.persona == p { turni[turni.count - 1].fine = inizio + 0.4 } else { turni.append(Turno(inizio: inizio, fine: inizio + 0.4, persona: p)) }
        }
        // Plenty of speech each elsewhere: nobody is a speaker with only a few words.
        let chi = Set(parole.map(\.1)).sorted()
        turni += chi.map { Turno(inizio: 1000 * Double($0 + 1), fine: 1000 * Double($0 + 1) + 100, persona: $0) }
        let lontane = chi.flatMap { p in (0..<40).map { w("l\($0)", 1000 * Double(p + 1) + Double($0)) } }
        return Array(ComponiRiunione.battute(tu: [], altri: altri + lontane, turni: turni).prefix { $0.inizio < 900 })
    }

    @Test func unPezzettoCheApreLaFraseDiUnAltroVaAQuellaFrase() {
        // «Secondo» | «me, se ci potete dare una mano.»: the sentence before is closed, the next one continues the fragment.
        let r = persone([("Processi.", 0), ("Secondo", 1), ("me,", 0), ("se", 0), ("ci", 0), ("potete", 0), ("aiutare.", 0)])
        #expect(r.map(\.testo) == ["Processi. Secondo me, se ci potete aiutare."])
    }

    @Test func unPezzettoCheContinuaLaFraseDiPrimaVaAQuellaFrase() {
        let r = persone([("hai", 0), ("visto", 0), ("nel", 0), ("video", 0), ("del", 0), ("procurement.", 1), ("Bene.", 0)])
        #expect(r.map(\.testo) == ["hai visto nel video del procurement. Bene."])
    }

    @Test func unaRispostaInMaiuscoloResta() {
        // «Sì, certo.» starts a sentence of its own: it's not a fragment of the interrupted one.
        // Four words: the sentence end is too far for the speaker change to move.
        let r = persone([("ti", 0), ("dice", 0), ("tre", 0), ("mesi", 0), ("Sì,", 1), ("certo,", 1), ("va", 1), ("bene.", 1), ("Bene.", 0)])
        #expect(r.map(\.parlante) == [.persona(1), .persona(2), .persona(1)])
    }

    @Test func unPezzettoTraDuePersoneDiverseCheLoContinuanoResta() {
        let r = persone([("a", 0), ("b", 0), ("c", 0), ("d", 0), ("e", 0), ("f", 0), ("g", 0), ("anche", 1), ("il", 1),
                         ("h", 2), ("i", 2), ("l", 2), ("m", 2), ("n", 2), ("o", 2), ("p.", 2)])
        #expect(r.map(\.testo) == ["a b c d e f g", "anche il", "h i l m n o p."])
    }

    @Test func piuDiSeiParoleNonSonoUnPezzetto() {
        let r = persone([("a", 0), ("b", 0), ("c", 0), ("d", 0), ("e", 0), ("f", 0), ("g", 0),
                         ("uno", 1), ("due", 1), ("tre", 1), ("quattro", 1), ("cinque", 1), ("sei", 1), ("sette.", 1)])
        #expect(r.map(\.testo) == ["a b c d e f g", "uno due tre quattro cinque sei sette."])
    }

    @Test func chiHaPochissimeParoleVaAllaPersonaPiuVicina() {
        // The third speaker has a single 0.6 s sentence over many seconds of speech: it goes to whoever speaks just before.
        let altri = (0..<30).map { w("a\($0)", Double($0) * 0.4) } + [w("Sicuramente", 12.2), w("tornerà.", 12.5)]
            + (0..<30).map { w("b\($0)", 20 + Double($0) * 0.4) }
        let turni = [Turno(inizio: 0, fine: 12, persona: 0), Turno(inizio: 12.1, fine: 13, persona: 2), Turno(inizio: 19.9, fine: 32, persona: 1)]
        let r = ComponiRiunione.battute(tu: [], altri: altri, turni: turni)
        #expect(Set(r.map(\.parlante)) == [.persona(1), .persona(2)])
        #expect(r.first { $0.testo.contains("Sicuramente") }?.parlante == .persona(1))
    }

    // MARK: echo inside your own voice

    @Test func quattroParoleDiEcoAttaccateAllaTuaVoceSiTolgono() {
        // Six words of yours and five of echo: under 70%, the whole group would stay.
        let mie0 = ["Vai,", "dai,", "adesso", "facciamolo", "entrare", "subito."].enumerated().map { w($1, 7.6 + 0.4 * Double($0)) }
        let tu = mie0 + [w("invece", 10.0), w("sto", 10.4), w("continuando", 10.8), w("a", 11.2), w("usare", 11.6)]
        let altri = [w("invece", 10.2), w("sto", 10.6), w("continuando", 11.0), w("a", 11.4), w("usare", 11.8), w("Parakit.", 12.2)]
        let mie = ComponiRiunione.battute(tu: tu, altri: altri, turni: nil).filter { $0.parlante == .tu }
        #expect(mie.map(\.testo) == ["Vai, dai, adesso facciamolo entrare subito."])
    }

    @Test func treParoleUgualiAttaccateAllaTuaVoceRestano() {
        let tu = [w("io", 10), w("dico", 10.4), w("di", 10.8), w("sì", 11.2), w("grazie", 11.6), w("ancora", 12.0), w("davvero.", 12.4)]
        let altri = [w("di", 11.0), w("sì", 11.4), w("grazie", 11.8), w("bene.", 13)]
        let mie = ComponiRiunione.battute(tu: tu, altri: altri, turni: nil).filter { $0.parlante == .tu }
        #expect(mie.map(\.testo) == ["io dico di sì grazie ancora davvero."])
    }

    // MARK: lines

    @Test func pausaSottoDueSecondiUnisceEDaDueSpezza() {
        let unite = ComponiRiunione.battute(tu: [w("uno", 1, 0.5), w("due", 3.25, 0.5)], altri: [], turni: nil)
        #expect(unite.map(\.testo) == ["uno due"])
        let spezzate = ComponiRiunione.battute(tu: [w("uno", 1, 0.5), w("due", 3.5, 0.5)], altri: [], turni: nil)
        #expect(spezzate.map(\.testo) == ["uno", "due"])
        #expect(spezzate[0].inizio == 1 && spezzate[0].fine == 1.5)
    }

    @Test func battutaLungaSiSpezzaDopoLaPrimaFineFraseOltreISessanta() {
        var parole = (0..<70).map { w("p\($0)", Double($0), 1) }
        parole[10].testo = "presto."
        parole[62].testo = "stop."
        let r = ComponiRiunione.battute(tu: parole, altri: [], turni: nil)
        #expect(r.count == 2)
        #expect(r[0].testo.hasSuffix("stop."))
        #expect(r[0].inizio == 0 && r[0].fine == 63)
        #expect(r[1].inizio == 63)
        #expect(r[1].testo.hasPrefix("p63"))
    }

    @Test func battutaLungaSenzaFineFraseNonSiSpezza() {
        let parole = (0..<70).map { w("p\($0)", Double($0), 1) }
        #expect(ComponiRiunione.battute(tu: parole, altri: [], turni: nil).count == 1)
    }

    @Test func paroleSenzaLettereSiAttaccanoSenzaSpazio() {
        let r = ComponiRiunione.battute(tu: [w("ciao", 1), w(",", 1.3), w("mondo", 1.6), w(".", 1.9)], altri: [], turni: nil)
        #expect(r.map(\.testo) == ["ciao, mondo."])
    }

    @Test func tuEAltriSiOrdinanoPerInizioEPerParitaPrimaGliAltri() {
        let altri = [w("a", 0, 0.4), w("b", 0.5, 0.4), w("c", 1.0, 0.4)]
        let tu = [w("x", 0.7), w("y", 5)]
        let r = ComponiRiunione.battute(tu: tu, altri: altri, turni: nil)
        // The others' line stays whole even if the microphone speaks in the middle.
        #expect(r.map(\.testo) == ["a b c", "x", "y"])
        #expect(r.map(\.parlante) == [.altri, .tu, .tu])

        let pari = ComponiRiunione.battute(tu: [w("tu", 2)], altri: [w("loro", 2)], turni: nil)
        #expect(pari.map(\.parlante) == [.altri, .tu])
    }

    @Test func trentamilaParoleInMenoDiUnSecondo() {
        let tu = (0..<15_000).map { w("tu\($0 % 400)", Double($0) * 0.45) }
        let altri = (0..<15_000).map { w("altro\($0 % 300)", Double($0) * 0.45 + 0.2) }
        let turni = (0..<3_000).map { Turno(inizio: Double($0) * 2.2, fine: Double($0) * 2.2 + 2.2, persona: $0 % 5) }
        let orologio = ContinuousClock()
        var risultato: [Battuta] = []
        let durata = orologio.measure { risultato = ComponiRiunione.battute(tu: tu, altri: altri, turni: turni) }
        #expect(!risultato.isEmpty)
        #expect(durata < .seconds(1))
    }
}

@Suite("ComponiRiunione: Markdown")
struct ComponiRiunioneMarkdownTests {
    private func riunione(app: String? = "Zoom", durata: TimeInterval = 45 * 60, stato: StatoRiunione = .completa) -> Riunione {
        Riunione(id: UUID(uuidString: "A1B2C3D4-0000-0000-0000-000000000000")!, inizio: data(15, 4), app: app, durata: durata, stato: stato)
    }

    @Test func formatoIntero() {
        let battute = [
            Battuta(parlante: .tu, inizio: 12.9, fine: 14, testo: "ciao a tutti"),
            Battuta(parlante: .persona(1), inizio: 15, fine: 20, testo: "buongiorno"),
            Battuta(parlante: .persona(2), inizio: 75 * 60 + 3, fine: 75 * 60 + 5, testo: "ok"),
        ]
        let atteso = """
        # Riunione su Zoom

        Inizio: 2026-12-16 15:04. Durata: 45 minuti. Parlanti: 3.
        Riunione: a1b2c3d4

        [00:12] **Tu:** ciao a tutti
        [00:15] **Persona 1:** buongiorno
        [75:03] **Persona 2:** ok

        """
        #expect(ComponiRiunione.markdown(riunione(), battute: battute, dizionario: Dizionario(voci: []), fuso: utc) == atteso)
    }

    @Test func altriERipetizioniContanoUnaVolta() {
        let battute = [
            Battuta(parlante: .altri, inizio: 1, fine: 2, testo: "uno"),
            Battuta(parlante: .tu, inizio: 3, fine: 4, testo: "due"),
            Battuta(parlante: .altri, inizio: 5, fine: 6, testo: "tre"),
        ]
        let m = ComponiRiunione.markdown(riunione(app: nil), battute: battute, dizionario: Dizionario(voci: []), fuso: utc)
        #expect(m == "# Riunione\n\nInizio: 2026-12-16 15:04. Durata: 45 minuti. Parlanti: 2.\nRiunione: a1b2c3d4\n\n[00:01] **Altri:** uno\n[00:03] **Tu:** due\n[00:05] **Altri:** tre\n")
    }

    @Test func durataArrotondataAiMinutiConMinimoUno() {
        let uno = Battuta(parlante: .tu, inizio: 0, fine: 1, testo: "a")
        func riga(_ durata: TimeInterval) -> String {
            ComponiRiunione.markdown(riunione(durata: durata), battute: [uno], dizionario: Dizionario(voci: []), fuso: utc)
                .split(separator: "\n")[1].description
        }
        #expect(riga(0) == "Inizio: 2026-12-16 15:04. Durata: 1 minuto. Parlanti: 1.")
        #expect(riga(20) == "Inizio: 2026-12-16 15:04. Durata: 1 minuto. Parlanti: 1.")
        #expect(riga(89) == "Inizio: 2026-12-16 15:04. Durata: 1 minuto. Parlanti: 1.")
        #expect(riga(90) == "Inizio: 2026-12-16 15:04. Durata: 2 minuti. Parlanti: 1.")
        #expect(riga(2 * 3600) == "Inizio: 2026-12-16 15:04. Durata: 120 minuti. Parlanti: 1.")
    }

    @Test func nessunaBattuta() {
        let m = ComponiRiunione.markdown(riunione(), battute: [], dizionario: Dizionario(voci: []), fuso: utc)
        #expect(m == "# Riunione su Zoom\n\nInizio: 2026-12-16 15:04. Durata: 45 minuti. Parlanti: 0.\nRiunione: a1b2c3d4\n\nNessuna parola riconosciuta.\n")
    }

    @Test func riunioneInterrotta() {
        let battute = [Battuta(parlante: .tu, inizio: 3, fine: 4, testo: "ciao")]
        let m = ComponiRiunione.markdown(riunione(stato: .interrotta), battute: battute, dizionario: Dizionario(voci: []), fuso: utc)
        let atteso = """
        # Riunione su Zoom

        Inizio: 2026-12-16 15:04. Durata: 45 minuti. Parlanti: 1.
        Riunione: a1b2c3d4

        Registrazione interrotta: la parte finale può mancare.

        [00:03] **Tu:** ciao

        """
        #expect(m == atteso)
        let vuota = ComponiRiunione.markdown(riunione(stato: .interrotta), battute: [], dizionario: Dizionario(voci: []), fuso: utc)
        #expect(vuota.hasSuffix("Registrazione interrotta: la parte finale può mancare.\n\nNessuna parola riconosciuta.\n"))
    }

    @Test func ilDizionarioSiApplicaAlTestoDiOgniBattuta() {
        let dizionario = Dizionario(voci: [VoceDizionario(sentito: "inaia", scritto: "Inaya")])
        let battute = [
            Battuta(parlante: .tu, inizio: 1, fine: 2, testo: "ciao da inaia"),
            Battuta(parlante: .persona(1), inizio: 3, fine: 4, testo: "inaia va bene"),
        ]
        let m = ComponiRiunione.markdown(riunione(), battute: battute, dizionario: dizionario, fuso: utc)
        #expect(m.hasSuffix("[00:01] **Tu:** ciao da Inaya\n[00:03] **Persona 1:** Inaya va bene\n"))
    }

    @Test func orarioNelFusoRichiesto() {
        let roma = TimeZone(identifier: "Europe/Rome")!
        let m = ComponiRiunione.markdown(riunione(), battute: [], dizionario: Dizionario(voci: []), fuso: roma)
        #expect(m.contains("Inizio: 2026-12-16 16:04."))
    }
}

@Suite("ComponiRiunione: nome del file")
struct ComponiRiunioneNomeFileTests {
    private func nome(_ app: String?, fuso: TimeZone = utc) -> String {
        ComponiRiunione.nomeFile(Riunione(inizio: data(15, 4), app: app), fuso: fuso)
    }

    @Test func formatoBase() {
        #expect(nome("Zoom") == "2026-12-16 15.04 Zoom")
        #expect(nome(nil) == "2026-12-16 15.04 Riunione")
        #expect(nome("Zoom", fuso: TimeZone(identifier: "Europe/Rome")!) == "2026-12-16 16.04 Zoom")
    }

    @Test func nomiDiAppConCaratteriNonAmmessi() {
        #expect(nome("Zoom/Meet: x") == "2026-12-16 15.04 ZoomMeet x")
        #expect(nome("a\u{07}b\nc") == "2026-12-16 15.04 abc")
        #expect(nome("///") == "2026-12-16 15.04 Riunione")
    }

    @Test func alPiuSessantaCaratteri() {
        let lungo = String(repeating: "a", count: 100)
        #expect(nome(lungo) == "2026-12-16 15.04 " + String(repeating: "a", count: 60))
    }
}

@Suite("ComponiRiunione: sottofondo")
struct ComponiRiunioneSottofondoTests {
    /// Words every 0.4 s at the given volume.
    private func parole(_ livelli: [Float]) -> ([Parola], [Float]) {
        (livelli.indices.map { w("p\($0)", 0.4 * Double($0)) }, livelli)
    }

    @Test func cinqueParoleDiFilaSottoIlCinquePerCentoSiTolgono() {
        let (p, l) = parole(Array(repeating: 1000, count: 10) + Array(repeating: 10, count: 5) + Array(repeating: 1000, count: 10))
        let r = ComponiRiunione.senzaSottofondo(p, livelli: l)
        #expect(r.count == 20)
        #expect(!r.contains { $0.testo == "p12" })
    }

    @Test func quattroParoleBasseRestano() {
        let (p, l) = parole(Array(repeating: 1000, count: 10) + Array(repeating: 10, count: 4) + Array(repeating: 1000, count: 10))
        #expect(ComponiRiunione.senzaSottofondo(p, livelli: l).count == 24)
    }

    @Test func nelTrattoBastaMetaSottoIlCinquePerCento() {
        // All under 10%, three out of six under 5%: the stretch is removed.
        let basso: [Float] = [10, 80, 10, 80, 10, 80]
        let (p, l) = parole(Array(repeating: 1000, count: 10) + basso + Array(repeating: 1000, count: 10))
        #expect(ComponiRiunione.senzaSottofondo(p, livelli: l).count == 20)
        // Two out of six: stays.
        let (p2, l2) = parole(Array(repeating: 1000, count: 10) + [10, 80, 80, 80, 10, 80] + Array(repeating: 1000, count: 10))
        #expect(ComponiRiunione.senzaSottofondo(p2, livelli: l2).count == 26)
    }

    @Test func unaParolaPiuForteSpezzaIlTratto() {
        let (p, l) = parole(Array(repeating: 1000, count: 10) + [10, 10, 10, 500, 10, 10, 10] + Array(repeating: 1000, count: 10))
        #expect(ComponiRiunione.senzaSottofondo(p, livelli: l).count == 27)
    }

    @Test func livelliSbagliatiNonTolgonoNiente() {
        let (p, _) = parole([10, 10, 10, 10, 10, 10])
        #expect(ComponiRiunione.senzaSottofondo(p, livelli: [1, 2]).count == 6)
        #expect(ComponiRiunione.senzaSottofondo(p, livelli: Array(repeating: 0, count: 6)).count == 6)
    }

    @Test func picchiDaUnWAV() throws {
        let cartella = FileManager.default.temporaryDirectory.appendingPathComponent("voce-livelli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cartella) }
        // One second of silence, then one second at half scale.
        let campioni: [Int16] = Array(repeating: 0, count: 16000) + Array(repeating: 16384, count: 16000)
        var d = Data("RIFF".utf8)
        func u32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func u16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let testa: [Data] = [u32(UInt32(36 + campioni.count * 2)), Data("WAVEfmt ".utf8), u32(16), u16(1), u16(1), u32(16000), u32(32000),
                             u16(2), u16(16), Data("data".utf8), u32(UInt32(campioni.count * 2))]
        for parte in testa { d.append(parte) }
        for c in campioni { d += u16(UInt16(bitPattern: c)) }
        let url = cartella.appendingPathComponent("s.wav")
        try d.write(to: url)
        let l = try LivelloParole.picchi([w("zitto", 0.2, 0.5), w("forte", 1.2, 0.5), w("corta", 1.5, 0.01)], audio: url)
        #expect(l[0] == 0)
        #expect(abs(l[1] - 0.5) < 0.001)
        #expect(abs(l[2] - 0.5) < 0.001)
    }
}

@Suite("ComponiRiunione: interventi dentro una battuta lunga")
struct ComponiRiunioneInterventiTests {
    /// Your voice: one word every 0.4 s from 10 s; `frasi` says after which words the sentence ends.
    private func monologo(_ n: Int, frasi: Set<Int> = [], pausaDopo: Int? = nil) -> [Parola] {
        var t = 10.0
        return (0..<n).map { i in
            let p = w(frasi.contains(i) ? "p\(i)." : "p\(i)", t)
            t += (i == pausaDopo) ? 0.9 : 0.4
            return p
        }
    }

    private func intervento(_ testi: [String], da inizio: Double) -> [Parola] {
        testi.enumerated().map { w($0.element, inizio + 0.3 * Double($0.offset)) }
    }

    @Test func unInterventoDiTreParoleSpezzaAllaFineFraseDopo() {
        let r = ComponiRiunione.battute(tu: monologo(20, frasi: [7]), altri: intervento(["Hai", "già", "ragione."], da: 12.5), turni: nil)
        #expect(r.map(\.parlante) == [.tu, .altri, .tu])
        #expect(r[0].testo.hasSuffix("p7."))
        #expect(r[2].testo.hasPrefix("p8"))
    }

    @Test func unCennoDiDueParoleNonSpezza() {
        let r = ComponiRiunione.battute(tu: monologo(20, frasi: [7]), altri: intervento(["Sì,", "certo."], da: 12.5), turni: nil)
        #expect(r.map(\.parlante) == [.tu, .altri])
    }

    @Test func senzaFineFraseSpezzaAllaPausaPiuLunga() {
        let r = ComponiRiunione.battute(tu: monologo(20, pausaDopo: 8), altri: intervento(["Hai", "già", "ragione."], da: 12.5), turni: nil)
        #expect(r.map(\.parlante) == [.tu, .altri, .tu])
        #expect(r[0].testo.hasSuffix("p8"))
    }

    @Test func seLaBattutaFinisceMentreLAltroParlaNonSiSpezza() {
        let r = ComponiRiunione.battute(tu: monologo(6, frasi: [2]), altri: intervento(["Hai", "già", "ragione", "tu."], da: 11.5), turni: nil)
        #expect(r.map(\.parlante) == [.tu, .altri])
    }

    @Test func laFraseAppenaFinitaPrimaDellInterventoVaBene() {
        // «p5.» ends at 12.3 s and the line resumes at 12.4 s; the interjection starts at 13.5 s.
        let r = ComponiRiunione.battute(tu: monologo(20, frasi: [5]), altri: intervento(["Hai", "già", "ragione."], da: 13.5), turni: nil)
        #expect(r.map(\.parlante) == [.tu, .altri, .tu])
        #expect(r[0].testo.hasSuffix("p5."))
        #expect(abs(r[2].inizio - 12.4) < 0.001)
    }

    @Test func piuInterventiSpezzanoPiuVolte() {
        let altri = intervento(["Hai", "già", "ragione."], da: 11.0) + intervento(["E", "poi", "dopo?"], da: 14.5)
        let r = ComponiRiunione.battute(tu: monologo(20, frasi: [3, 12]), altri: altri, turni: nil)
        #expect(r.map(\.parlante) == [.tu, .altri, .tu, .altri, .tu])
    }
}

@Suite("ComponiRiunione: segni e pause nel testo")
struct ComponiSegniPauseTests {
    private func riunione(segni: [TimeInterval]? = nil, pause: [Pausa]? = nil) -> Riunione {
        var r = Riunione(inizio: data(15, 4), app: "Zoom", durata: 600, stato: .completa)
        r.segni = segni
        r.pause = pause
        return r
    }

    private func righe(_ r: Riunione, _ battute: [Battuta]) -> [String] {
        let m = ComponiRiunione.markdown(r, battute: battute, dizionario: Dizionario(voci: []), fuso: utc)
        return m.split(separator: "\n").map(String.init).filter { $0.hasPrefix("[") }
    }

    @Test func segnoEPausaPrimaDellaBattutaCheCominciaDopo() {
        let battute = [
            Battuta(parlante: .tu, inizio: 10, fine: 20, testo: "Uno."),
            Battuta(parlante: .persona(1), inizio: 70, fine: 80, testo: "Due."),
            Battuta(parlante: .tu, inizio: 200, fine: 210, testo: "Tre."),
        ]
        let r = riunione(segni: [65], pause: [Pausa(inizio: 90, fine: 185)])
        #expect(righe(r, battute) == [
            "[00:10] **Tu:** Uno.",
            "[01:05] — Segno —",
            "[01:10] **Persona 1:** Due.",
            "[01:30] — Pausa fino a 03:05 —",
            "[03:20] **Tu:** Tre.",
        ])
    }

    @Test func segnoDopoLUltimaBattutaVaInFondo() {
        let battute = [Battuta(parlante: .tu, inizio: 10, fine: 20, testo: "Uno.")]
        #expect(righe(riunione(segni: [300]), battute) == ["[00:10] **Tu:** Uno.", "[05:00] — Segno —"])
    }

    @Test func lOrdineDelleBattuteNonCambia() {
        // A resumption started just before the interjection preceding it stays after it.
        let battute = [
            Battuta(parlante: .persona(1), inizio: 50, fine: 55, testo: "Intervento."),
            Battuta(parlante: .tu, inizio: 49, fine: 60, testo: "Ripresa."),
        ]
        #expect(righe(riunione(), battute) == ["[00:50] **Persona 1:** Intervento.", "[00:49] **Tu:** Ripresa."])
    }

    @Test func senzaParoleISegniRestano() {
        let m = ComponiRiunione.markdown(riunione(segni: [5]), battute: [], dizionario: Dizionario(voci: []), fuso: utc)
        #expect(m.contains("Nessuna parola riconosciuta."))
        #expect(m.contains("[00:05] — Segno —"))
    }

    @Test func riunioneVecchiaSenzaCampiSiLegge() throws {
        let json = #"{"app":"Zoom","durata":60,"id":"176D6241-313C-4693-8AD3-963AF4B06FA5","inizio":0,"stato":"completa"}"#
        let r = try JSONDecoder().decode(Riunione.self, from: Data(json.utf8))
        #expect(r.segni == nil)
        #expect(r.pause == nil)
        #expect(r.importata == nil)
    }
}

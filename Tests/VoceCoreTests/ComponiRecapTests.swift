import Foundation
import Testing
import VoceCore

@Suite struct ComponiRecapTests {
    /// Line `n` has id `n` and starts at second `n + 1`.
    private func righe(_ battute: [(String, String)]) -> [TestoRiunione.Riga] {
        let markdown = battute.enumerated()
            .map { n, battuta in "[00:\(String(format: "%02d", n + 1))] **\(battuta.0):** \(battuta.1)" }
            .joined(separator: "\n\n")
        return TestoRiunione.leggi(markdown).righe
    }

    private var festa: [TestoRiunione.Riga] {
        righe([
            ("Marta", "Quante copie facciamo per la serata?"),
            ("Luca", "Va bene, il volantino si stampa in trecento copie."),
            ("Marta", "La tipografia la chiamo io entro venerdì."),
        ])
    }

    private var catering: [TestoRiunione.Riga] {
        righe([
            ("Marta", "Buongiorno a tutti, cominciamo pure."),
            ("Luca", "Il preventivo del catering va approvato entro venerdì."),
            ("Marta", "Passiamo alla sala."),
            ("Luca", "La stanza è già prenotata."),
            ("Marta", "Poi ci sono le sedie."),
            ("Luca", "Quelle arrivano con il camion."),
            ("Marta", "Bene, altro non vedo."),
        ])
    }

    private func risposta(_ tipo: String, _ testo: String, chi: String = "nessuno", riga: Int) -> String {
        #"{"punti":[{"tipo":"\#(tipo)","testo":"\#(testo)","chi":"\#(chi)","riga":\#(riga)}]}"#
    }

    private func schema(_ domanda: DomandaRecap, elenco: String, chi: String) throws -> [String]? {
        let dati = try #require(domanda.schema)
        let radice = try #require(try JSONSerialization.jsonObject(with: dati) as? [String: Any])
        let proprieta = radice["properties"] as? [String: Any]
        let voci = (proprieta?[elenco] as? [String: Any])?["items"] as? [String: Any]
        let campo = (voci?["properties"] as? [String: Any])?[chi] as? [String: Any]
        return campo?["enum"] as? [String]
    }

    // MARK: chunks

    @Test func pezziConLeUltimeRigheRipetute() {
        var linee: [String] = []
        for (n, lettera) in "abcdefghil".enumerated() {
            linee.append("[00:\(String(format: "%02d", n))] **Marta:** nota \(lettera)")
            if n == 4 { linee.append("[00:04] — Segno —") }
        }
        let tutte = TestoRiunione.leggi(linee.joined(separator: "\n\n")).righe
        let parlate = tutte.filter { $0.chi != nil }

        let pezzi = ComponiRecap.pezzi(tutte, caratteri: 60)

        #expect(pezzi.count > 1)
        for (prima, dopo) in zip(pezzi, pezzi.dropFirst()) {
            #expect(Array(dopo.prefix(3)) == Array(prima.suffix(3)))
        }
        #expect(parlate.allSatisfy { riga in pezzi.contains { $0.contains(riga) } })
        #expect(pezzi.allSatisfy { $0.allSatisfy { $0.chi != nil } })
        #expect(ComponiRecap.pezzi([]) == [])
    }

    // MARK: requests

    @Test func domandaInItaliano() throws {
        let pezzo = festa
        let domanda = ComponiRecap.domanda(pezzo: pezzo, parte: 2, di: 3, nomi: ["Marta", "Luca"], lingua: .italiano, cerca: .esiti)

        #expect(domanda.richiesta.contains("[\(pezzo[0].id)] Marta: \(pezzo[0].testo)"))
        #expect(domanda.richiesta.contains("Qui sotto c'è la parte 2 di 3"))
        #expect(domanda.sistema.hasPrefix("Scrivi il verbale"))
        #expect(domanda.massimo == 1500)
        #expect(try schema(domanda, elenco: "compiti", chi: "chi") == ["Luca", "Marta", "nessuno"])
        try ordine(domanda, ["\"compiti\":{", "\"testo\":{", "\"chi\":{", "\"riga\":{", "\"decisioni\":{", "\"domande\":{"])
    }

    @Test func domandaDeiPuntiChiave() throws {
        let italiano = ComponiRecap.domanda(pezzo: festa, parte: 1, di: 1, nomi: ["Marta", "Luca"], lingua: .italiano, cerca: .punti)
        let inglese = ComponiRecap.domanda(pezzo: festa, parte: 1, di: 1, nomi: ["Marta", "Luca"], lingua: .inglese, cerca: .punti)

        #expect(italiano.richiesta.contains("Qui sotto c'è il testo della trascrizione"))
        #expect(italiano.richiesta.contains("al massimo 6 per questa parte"))
        #expect(!italiano.richiesta.contains("{massimo}"))
        #expect(inglese.richiesta.contains("at most 6 for this part"))
        // Nobody owns a key point: the schema has no person to pick.
        let scritto = String(decoding: try #require(italiano.schema), as: UTF8.self)
        #expect(!scritto.contains("enum"))
        try ordine(italiano, ["\"punti\":{", "\"testo\":{", "\"riga\":{"])
        try ordine(inglese, ["\"points\":{", "\"text\":{", "\"line\":{"])
    }

    /// Every request that wants JSON shows the JSON it wants: without it the model thinks aloud and answers nothing.
    @Test func ogniRichiestaMostraIlSuoJSON() throws {
        for lingua in [LinguaRecap.italiano, .inglese] {
            for cerca in ComponiRecap.Cerca.allCases {
                let domanda = ComponiRecap.domanda(pezzo: festa, parte: 1, di: 1, nomi: ["Marta"], lingua: lingua, cerca: cerca)
                #expect(domanda.richiesta.contains("{\""))
                #expect(!domanda.richiesta.contains("{{"))
                #expect(!domanda.richiesta.contains("{parte}"))
            }
        }
    }

    /// The model writes lists and fields in the schema's order: tasks first, and the sentence before person and line.
    private func ordine(_ domanda: DomandaRecap, _ chiavi: [String]) throws {
        let scritto = String(decoding: try #require(domanda.schema), as: UTF8.self)
        let posti = try chiavi.map { try #require(scritto.range(of: $0)).lowerBound }
        #expect(posti == posti.sorted())
    }

    @Test func domandaInInglese() throws {
        let domanda = ComponiRecap.domanda(pezzo: festa, parte: 1, di: 1, nomi: ["Marta", "Luca"], lingua: .inglese, cerca: .esiti)

        #expect(domanda.richiesta.contains("Below is the whole of a meeting transcript"))
        #expect(try schema(domanda, elenco: "tasks", chi: "who") == ["Luca", "Marta", "nobody"])
        try ordine(domanda, ["\"tasks\":{", "\"text\":{", "\"who\":{", "\"line\":{", "\"decisions\":{", "\"questions\":{"])
    }

    // MARK: answers

    @Test func puntiDaUnaRispostaPulita() {
        let pezzo = festa
        let testo = #"""
        {"punti":[{"tipo":"compito","testo":"Chiamare la tipografia entro venerdì.","chi":"Marta","riga":2},
        {"tipo":"decisione","testo":"Il volantino della festa si stampa in trecento copie.","chi":"Luca","riga":1}]}
        """#

        let punti = ComponiRecap.punti(dalla: testo, pezzo: pezzo, lingua: .italiano)

        #expect(punti.map(\.tipo) == [.compito, .decisione])
        #expect(punti.map(\.chi) == ["Marta", nil])
        #expect(punti.map(\.riga) == [pezzo[2].id, pezzo[1].id])
        #expect(punti.map(\.secondi) == [pezzo[2].tempo, pezzo[1].tempo])
        #expect(punti.map(\.daControllare) == [nil, nil])
    }

    @Test func puntiConChiaviInglesi() {
        let testo = #"{"points":[{"type":"task","text":"Chiamare la tipografia entro venerdì.","who":"nobody","line":2}]}"#

        let punti = ComponiRecap.punti(dalla: testo, pezzo: festa, lingua: .italiano)

        #expect(punti.map(\.tipo) == [.compito])
        #expect(punti.map(\.chi) == [nil])
        #expect(punti.map(\.riga) == [2])
    }

    @Test func puntiDaUnaRispostaTagliata() {
        let testo = #"{"punti":[{"tipo":"compito","testo":"Chiamare la tipografia entro venerdì.","chi":"Marta","riga":2},"#
            + #"{"tipo":"decisione","testo":"Il volantino si stampa in trecento copie.","chi":"nessuno","riga":1},{"tipo":"comp"#

        let punti = ComponiRecap.punti(dalla: testo, pezzo: festa, lingua: .italiano)

        #expect(punti.map(\.tipo) == [.compito, .decisione])
    }

    @Test func rigaSbagliataDiDuePosizioni() {
        let testo = risposta("decisione", "Approvare il preventivo del catering entro venerdì.", riga: 3)

        let punti = ComponiRecap.punti(dalla: testo, pezzo: catering, lingua: .italiano)

        #expect(punti.map(\.riga) == [1])
        #expect(punti.map(\.daControllare) == [nil])
    }

    @Test func rigaLontanaRitrovataNelPezzo() {
        let testo = risposta("decisione", "Approvare il preventivo del catering entro venerdì.", riga: 6)

        let punti = ComponiRecap.punti(dalla: testo, pezzo: catering, lingua: .italiano)

        #expect(punti.map(\.riga) == [1])
        #expect(punti.map(\.daControllare) == [nil])
    }

    @Test func rigaCheNonSomiglia() {
        let frase = "Comprare un furgone nuovo aziendale."

        #expect(ComponiRecap.punti(dalla: risposta("decisione", frase, riga: 99), pezzo: catering, lingua: .italiano) == [])
        let tenuti = ComponiRecap.punti(dalla: risposta("decisione", frase, riga: 2), pezzo: catering, lingua: .italiano)
        #expect(tenuti.map(\.riga) == [2])
        #expect(tenuti.map(\.daControllare) == [true])
    }

    @Test func numeriDaControllare() {
        let pezzo = righe([("Marta", "Facciamo trecento volantini e basta.")])
        let sbagliato = risposta("decisione", "Si stampano quattrocento volantini.", riga: 0)
        let inCifre = risposta("decisione", "Si stampano 300 volantini.", riga: 0)

        #expect(ComponiRecap.punti(dalla: sbagliato, pezzo: pezzo, lingua: .italiano).map(\.daControllare) == [true])
        #expect(ComponiRecap.punti(dalla: inCifre, pezzo: pezzo, lingua: .italiano).map(\.daControllare) == [nil])
    }

    @Test func rispostaSenzaPunti() {
        #expect(ComponiRecap.punti(dalla: "Non ho trovato niente.", pezzo: festa, lingua: .italiano) == [])
        #expect(ComponiRecap.punti(dalla: #"{"punti":[]}"#, pezzo: festa, lingua: .italiano) == [])
    }

    /// One list a kind: the kind of an entry is the list it sits in.
    @Test func puntiDaElenchiPerTipo() {
        let risposta = #"{"compiti":[{"testo":"Chiamare la tipografia entro venerdì.","chi":"Marta","riga":2}],"#
            + #""decisioni":[{"testo":"Il volantino si stampa in trecento copie.","riga":1}],"domande":[]}"#
        let punti = ComponiRecap.punti(dalla: risposta, pezzo: festa, lingua: .italiano)

        #expect(punti.map(\.tipo) == [.compito, .decisione])
        #expect(punti.map(\.chi) == ["Marta", nil])
        #expect(punti.map(\.riga) == [2, 1])
        #expect(ComponiRecap.siLegge(risposta))

        let chiave = ComponiRecap.punti(dalla: #"{"points":[{"text":"Il volantino esce in trecento copie.","line":1}]}"#,
                                        pezzo: festa, lingua: .inglese)
        #expect(chiave.map(\.tipo) == [.punto])
        #expect(chiave.map(\.riga) == [1])
    }

    /// Cut in half, an entry still belongs to the last list opened before it.
    @Test func elenchiPerTipoTagliati() {
        let risposta = #"{"compiti":[{"testo":"Chiamare la tipografia entro venerdì.","chi":"Marta","riga":2}],"#
            + #""decisioni":[{"testo":"Il volantino si stampa in trecento copie.","riga":1},{"testo":"La tipogr"#
        let punti = ComponiRecap.punti(dalla: risposta, pezzo: festa, lingua: .italiano)

        #expect(punti.map(\.tipo) == [.compito, .decisione])
        #expect(ComponiRecap.siLegge(risposta))
        #expect(!ComponiRecap.siLegge(#"{"compiti":[{"testo":"Chiam"#))
        #expect(!ComponiRecap.siLegge(""))
    }

    // MARK: merge and summary

    @Test func unisciToglieIDoppioni() {
        func punto(_ tipo: PuntoRecap.Tipo, _ testo: String, riga: Int, chi: String? = nil) -> PuntoRecap {
            PuntoRecap(tipo: tipo, testo: testo, chi: chi, riga: riga, secondi: TimeInterval(riga))
        }
        let sala = "La sala grande viene prenotata per sabato."

        let vicine = ComponiRecap.unisci([punto(.decisione, sala, riga: 4), punto(.decisione, sala, riga: 5)])
        #expect(vicine.map(\.riga) == [4])

        let lontane = ComponiRecap.unisci([punto(.decisione, sala, riga: 14), punto(.decisione, sala, riga: 4)])
        #expect(lontane.map(\.riga) == [4, 14])

        let compiti = ComponiRecap.unisci([
            punto(.compito, "Prenotare la sala grande per sabato.", riga: 20, chi: "Luca"),
            punto(.domanda, "Resta aperto il prezzo del biglietto.", riga: 10),
            punto(.compito, "Prenotare la sala grande per sabato.", riga: 1, chi: "Marta"),
        ])
        #expect(compiti.map(\.riga) == [10, 20])
        #expect(compiti.map(\.chi) == [nil, "Luca"])
    }

    /// A key point that only says a task or a decision again is dropped; one that says something else stays.
    @Test func unisciToglieIPuntiCheRipetono() {
        func punto(_ tipo: PuntoRecap.Tipo, _ testo: String, riga: Int) -> PuntoRecap {
            PuntoRecap(tipo: tipo, testo: testo, riga: riga, secondi: TimeInterval(riga))
        }
        let uniti = ComponiRecap.unisci([
            punto(.punto, "È stato deciso che la sala grande viene prenotata per sabato sera.", riga: 4),
            punto(.punto, "L'anno scorso i volantini sono finiti subito.", riga: 2),
            punto(.decisione, "La sala grande viene prenotata per sabato.", riga: 30),
            punto(.punto, "L'anno scorso i volantini sono finiti quasi subito.", riga: 40),
            punto(.domanda, "I volantini dell'anno scorso sono finiti subito?", riga: 41),
        ])

        #expect(uniti.map(\.tipo) == [.punto, .decisione, .domanda])
        #expect(uniti.map(\.riga) == [2, 30, 41])
    }

    // MARK: choice of key points

    private func tanti(_ quanti: Int) -> [PuntoRecap] {
        [PuntoRecap(tipo: .compito, testo: "Chiamare la tipografia.", chi: "Marta", riga: 0, secondi: 0)]
            + (1...quanti).map { PuntoRecap(tipo: .punto, testo: "Punto numero \($0).", riga: $0, secondi: TimeInterval($0 * 65)) }
    }

    @Test func tettoDeiPuntiChiave() {
        #expect(ComponiRecap.tetto(secondi: 0) == 8)
        #expect(ComponiRecap.tetto(secondi: 12 * 60) == 8)
        #expect(ComponiRecap.tetto(secondi: 25 * 60) == 12)
        #expect(ComponiRecap.tetto(secondi: 90 * 60) == 16)
    }

    @Test func domandaDellaScelta() throws {
        #expect(ComponiRecap.domandaScelta(tanti(8), tetto: 8, lingua: .italiano) == nil)

        let domanda = try #require(ComponiRecap.domandaScelta(tanti(9), tetto: 8, lingua: .italiano))
        #expect(domanda.richiesta.contains("Scegli i 8 punti"))
        #expect(domanda.richiesta.contains("1 · 01:05 · Punto numero 1."))
        #expect(domanda.richiesta.contains("9 · 09:45 · Punto numero 9."))
        // Tasks are not up for choice.
        #expect(!domanda.richiesta.contains("tipografia"))
        #expect(domanda.richiesta.contains(#"{"tieni":[1,2,5]}"#))
        #expect(String(decoding: try #require(domanda.schema), as: UTF8.self).contains(#""tieni":{"type":"array""#))

        let inglese = try #require(ComponiRecap.domandaScelta(tanti(9), tetto: 8, lingua: .inglese))
        #expect(inglese.richiesta.contains(#"{"keep":[1,2,5]}"#))
        #expect(String(decoding: try #require(inglese.schema), as: UTF8.self).contains(#""keep":{"type":"array""#))
    }

    @Test func sceltaDeiPuntiChiave() {
        let punti = tanti(12)

        let scelti = ComponiRecap.scelti(dalla: #"{"tieni":[2,2,5,7,9,40,0]}"#, tra: punti, tetto: 8)
        #expect(scelti.map(\.riga) == [0, 2, 5, 7, 9])

        // More than asked: the first ones in the model's order hold.
        let troppi = ComponiRecap.scelti(dalla: #"{"keep":[12,1,2,3,4,5,6,7,8,9]}"#, tra: punti, tetto: 8)
        #expect(troppi.map(\.riga) == [0, 1, 2, 3, 4, 5, 6, 7, 12])

        // Too few, or nothing to read: no choice was made and every point stays.
        #expect(ComponiRecap.scelti(dalla: #"{"tieni":[1,2,3]}"#, tra: punti, tetto: 8) == punti)
        #expect(ComponiRecap.scelti(dalla: "", tra: punti, tetto: 8) == punti)
        #expect(ComponiRecap.scelti(dalla: #"{"tieni":"tutti"}"#, tra: punti, tetto: 8) == punti)
    }

    @Test func domandaDelRiassunto() {
        let punti = [PuntoRecap(tipo: .decisione, testo: "La sala si prenota.", riga: 1, secondi: 1)]

        let italiano = ComponiRecap.domandaRiassunto(punti, lingua: .italiano)
        let inglese = ComponiRecap.domandaRiassunto(punti, lingua: .inglese)

        #expect(italiano.schema == nil)
        #expect(italiano.massimo == 260)
        #expect(italiano.richiesta.contains("- decisione: La sala si prenota."))
        #expect(inglese.richiesta.contains("- decision: La sala si prenota."))
    }

    // MARK: language

    @Test func linguaDellaRiunione() {
        let italiano = righe([
            ("Marta", "Buongiorno a tutti, oggi dobbiamo decidere quante copie del volantino stampare."),
            ("Luca", "Secondo me trecento bastano, la tipografia ce le consegna entro venerdì."),
        ])
        let inglese = righe([
            ("Marta", "Good morning everyone, today we need to decide how many flyers we should print."),
            ("Luca", "I think three hundred are enough, the print shop can deliver them by Friday."),
        ])

        #expect(ComponiRecap.lingua(di: italiano) == .italiano)
        #expect(ComponiRecap.lingua(di: inglese) == .inglese)
        #expect(ComponiRecap.lingua(di: []) == .inglese)
    }
}

import Foundation
import NaturalLanguage

/// Turns a transcript into requests for the model and the model's answers into points. No model in here: only text in and out.
public enum ComponiRecap {
    /// The language to write the request in, from what was said.
    public static func lingua(di righe: [TestoRiunione.Riga]) -> LinguaRecap {
        let detto = parlate(righe).map(\.testo).joined(separator: " ")
        let riconoscitore = NLLanguageRecognizer()
        riconoscitore.processString(String(detto.prefix(4000)))
        return riconoscitore.dominantLanguage == .italian ? .italiano : .inglese
    }

    /// The spoken lines cut into chunks the model reads one at a time, with a few lines repeated between neighbours.
    public static func pezzi(_ righe: [TestoRiunione.Riga], caratteri: Int = 7000, sovrapposte: Int = 3) -> [[TestoRiunione.Riga]] {
        var gruppi: [[TestoRiunione.Riga]] = []
        var corrente: [TestoRiunione.Riga] = []
        var lunghi = 0
        for riga in parlate(righe) {
            if lunghi + riga.testo.count > caratteri, !corrente.isEmpty {
                gruppi.append(corrente)
                corrente = Array(corrente.suffix(sovrapposte))
                lunghi = corrente.reduce(0) { $0 + $1.testo.count }
            }
            corrente.append(riga)
            lunghi += riga.testo.count + 20
        }
        if !corrente.isEmpty { gruppi.append(corrente) }
        return gruppi
    }

    /// The request that extracts the points of one chunk. `nomi` are the speakers of the whole meeting.
    public static func domanda(pezzo: [TestoRiunione.Riga], parte: Int, di totale: Int, nomi: [String], lingua: LinguaRecap) -> DomandaRecap {
        let elenco = parlate(pezzo).map { "[\($0.id)] \($0.chi ?? ""): \($0.testo)" }.joined(separator: "\n")
        let quale: String
        let sistema: String
        let richiesta: String
        switch lingua {
        case .italiano:
            quale = totale == 1 ? "il testo" : "la parte \(parte) di \(totale)"
            sistema = sistemaItaliano
            richiesta = estraiItaliano
        case .inglese:
            quale = totale == 1 ? "the whole" : "part \(parte) of \(totale)"
            sistema = sistemaInglese
            richiesta = estraiInglese
        }
        return DomandaRecap(sistema: sistema, richiesta: richiesta.replacingOccurrences(of: "{parte}", with: quale) + elenco,
                            schema: schema(nomi: nomi, lingua: lingua), massimo: 2000, temperatura: 0)
    }

    /// The points in the model's answer to `domanda`, each tied to a line of the chunk and checked in code.
    public static func punti(dalla risposta: String, pezzo: [TestoRiunione.Riga], lingua: LinguaRecap) -> [PuntoRecap] {
        let righe = parlate(pezzo)
        guard !righe.isEmpty else { return [] }
        // Both sets of keys are accepted whatever the language: the model doesn't always follow the one of the request.
        return (oggetti(in: risposta) ?? []).compactMap { punto(da: $0, righe: righe) }
    }

    /// False when an answer holds neither a list of points, even an empty one, nor a single whole point: the model
    /// lost its way, which is not the same as a meeting with nothing to note.
    public static func siLegge(_ risposta: String) -> Bool { oggetti(in: risposta) != nil }

    /// The points of every chunk in time order, without the repeats the overlap brings.
    public static func unisci(_ punti: [PuntoRecap]) -> [PuntoRecap] {
        var unici: [PuntoRecap] = []
        for punto in inOrdine(punti) {
            let doppio = unici.firstIndex { tenuto in
                tenuto.tipo == punto.tipo && somiglia(punto.testo, tenuto.testo) > 0.6
                    && (punto.tipo == .compito || abs(tenuto.riga - punto.riga) <= 2)
            }
            guard let doppio else {
                unici.append(punto)
                continue
            }
            // The same task said again later with another name: the last one holds.
            if punto.tipo == .compito, punto.chi != unici[doppio].chi { unici[doppio] = punto }
        }
        // A later task that took the place of an earlier one goes back to its own time.
        return inOrdine(unici)
    }

    /// The request for a few sentences on top, written from the points only. Free text, no schema.
    public static func domandaRiassunto(_ punti: [PuntoRecap], lingua: LinguaRecap) -> DomandaRecap {
        let elenco = punti.map { "- \(nome($0.tipo, lingua: lingua)): \($0.testo)" }.joined(separator: "\n")
        let sistema = lingua == .italiano ? sistemaRiassuntoItaliano : sistemaRiassuntoInglese
        let richiesta = lingua == .italiano ? riassuntoItaliano : riassuntoInglese
        return DomandaRecap(sistema: sistema, richiesta: richiesta + elenco, schema: nil, massimo: 260, temperatura: 0)
    }

    // MARK: lines

    /// Marks and pauses are not part of what was said.
    private static func parlate(_ righe: [TestoRiunione.Riga]) -> [TestoRiunione.Riga] {
        righe.filter { $0.chi != nil && !$0.testo.isEmpty }
    }

    /// Share of the words of `a` found in `b` (first five letters, so that plurals and verb endings match).
    private static func somiglia(_ a: String, _ b: String) -> Double {
        let prime = radici(a)
        guard !prime.isEmpty else { return 0 }
        let seconde = Set(radici(b))
        return Double(prime.filter(seconde.contains).count) / Double(prime.count)
    }

    private static func radici(_ testo: String) -> [String] {
        NumeriDetti.forma(testo).split(separator: " ").filter { $0.count > 3 }.map { String($0.prefix(5)) }
    }

    // MARK: answers

    /// The point objects of an answer, whole, wrapped in other words, or cut short. Nil if there is nothing to read.
    private static func oggetti(in risposta: String) -> [[String: Any]]? {
        var letto = oggetto(risposta)
        if letto == nil, let apre = risposta.firstIndex(of: "{"), let chiude = risposta.lastIndex(of: "}"), apre < chiude {
            letto = oggetto(String(risposta[apre...chiude]))
        }
        if let letto {
            guard let elenco = (letto["punti"] ?? letto["points"]) as? [Any] else { return nil }
            return elenco.compactMap { $0 as? [String: Any] }
        }
        // An answer cut in half: keep the objects that were closed.
        guard let inizio = risposta.firstIndex(of: "[") else { return nil }
        let chiusi = risposta[inizio...].matches(of: #/\{[^{}]*\}/#).compactMap { oggetto(String($0.output)) }
        return chiusi.isEmpty ? nil : chiusi
    }

    private static func oggetto(_ testo: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(testo.utf8))) as? [String: Any]
    }

    /// One point of the answer, or nil when it has no type, no text, no line, or nothing in the chunk to tie it to.
    private static func punto(da voce: [String: Any], righe: [TestoRiunione.Riga]) -> PuntoRecap? {
        guard let detto = (voce["tipo"] ?? voce["type"]) as? String, let tipo = tipi[detto],
              let scritto = (voce["testo"] ?? voce["text"]) as? String,
              let dichiarata = intero(voce["riga"] ?? voce["line"])
        else { return nil }
        let testo = scritto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !testo.isEmpty, let (posizione, sicura) = aggancio(testo, dichiarata: dichiarata, righe: righe) else { return nil }

        var chi: String?
        if tipo == .compito, let nome = (voce["chi"] ?? voce["who"]) as? String {
            let pulito = nome.trimmingCharacters(in: .whitespacesAndNewlines)
            if !["", "nessuno", "nobody"].contains(pulito) { chi = pulito }
        }

        let intorno = righe[attorno(posizione, in: righe)].map(\.testo).joined(separator: " ")
        let mancanti = NumeriDetti.numeri(in: testo, soloCerti: true).subtracting(NumeriDetti.numeri(in: intorno))
        return PuntoRecap(tipo: tipo, testo: testo, chi: chi, riga: righe[posizione].id, secondi: righe[posizione].tempo,
                          daControllare: sicura && mancanti.isEmpty ? nil : true)
    }

    /// A JSON number without decimals. `true` bridges to 1, so booleans are turned away first.
    private static func intero(_ valore: Any?) -> Int? {
        guard let numero = valore as? NSNumber, CFGetTypeID(numero) != CFBooleanGetTypeID() else { return nil }
        return numero as? Int
    }

    /// The position of the line that talks about the point, and whether the words confirm it.
    /// The line the model declared is where the search starts; distances are positions in the chunk, not ids.
    private static func aggancio(_ testo: String, dichiarata: Int, righe: [TestoRiunione.Riga]) -> (Int, Bool)? {
        let qui = righe.firstIndex { $0.id == dichiarata }
        func quanto(_ posizione: Int) -> Double { somiglia(testo, righe[posizione].testo) }
        func migliore(in posizioni: Range<Int>) -> (posizione: Int, forza: Double)? {
            var scelta: (posizione: Int, forza: Double)?
            for posizione in posizioni {
                let forza = quanto(posizione)
                if scelta == nil || forza > scelta!.forza { scelta = (posizione, forza) }
            }
            return scelta
        }

        if let qui, let vicina = migliore(in: attorno(qui, in: righe)), vicina.forza >= 0.25 { return (vicina.posizione, true) }
        if let altrove = migliore(in: righe.indices), altrove.forza >= 0.5 { return (altrove.posizione, true) }
        return qui.map { ($0, false) }
    }

    /// The positions up to three lines before and after one.
    private static func attorno(_ posizione: Int, in righe: [TestoRiunione.Riga]) -> Range<Int> {
        max(0, posizione - 3)..<min(righe.count, posizione + 4)
    }

    private static func inOrdine(_ punti: [PuntoRecap]) -> [PuntoRecap] {
        punti.enumerated().sorted { ($0.element.riga, $0.offset) < ($1.element.riga, $1.offset) }.map(\.element)
    }

    // MARK: types

    private static let tipi: [String: PuntoRecap.Tipo] = [
        "decisione": .decisione, "compito": .compito, "domanda": .domanda,
        "decision": .decisione, "task": .compito, "question": .domanda,
    ]

    private static func nome(_ tipo: PuntoRecap.Tipo, lingua: LinguaRecap) -> String {
        guard lingua == .inglese else { return tipo.rawValue }
        switch tipo {
        case .decisione: return "decision"
        case .compito: return "task"
        case .domanda: return "question"
        }
    }

    /// Written by hand and not from a dictionary: the model writes the fields in the schema's order, and it must know
    /// what kind of point it is writing and what it says before it picks a person and a line. Sorted keys would put the person first.
    private static func schema(nomi: [String], lingua: LinguaRecap) -> Data? {
        let italiano = lingua == .italiano
        let elenco = italiano ? "punti" : "points"
        let tipo = italiano ? "tipo" : "type"
        let testo = italiano ? "testo" : "text"
        let chi = italiano ? "chi" : "who"
        let riga = italiano ? "riga" : "line"
        func lista(_ voci: [String]) -> String? {
            (try? JSONSerialization.data(withJSONObject: voci)).map { String(decoding: $0, as: UTF8.self) }
        }
        guard let tipi = lista(PuntoRecap.Tipo.allCases.map { nome($0, lingua: lingua) }),
              let persone = lista(nomi.sorted() + [italiano ? "nessuno" : "nobody"]) else { return nil }
        let voce = #"{"type":"object","properties":{""# + tipo + #"":{"type":"string","enum":"# + tipi
            + #"},""# + testo + #"":{"type":"string"},""# + chi + #"":{"type":"string","enum":"# + persone
            + #"},""# + riga + #"":{"type":"integer"}},"required":[""# + [tipo, testo, chi, riga].joined(separator: #"",""#) + #""]}"#
        let radice = #"{"type":"object","properties":{""# + elenco + #"":{"type":"array","items":"# + voce
            + #"}},"required":[""# + elenco + #""]}"#
        return Data(radice.utf8)
    }

    // MARK: requests
    // Measured on a bench exactly as written: a changed word changes the results.

    private static let sistemaItaliano = "Estrai fatti dalla trascrizione di una riunione. Usa solo ciò che il testo dice. "
        + "Scrivi nella lingua della trascrizione. Non aggiungere nomi, date o numeri che non ci sono."

    private static let estraiItaliano = """
    Qui sotto c'è {parte} della trascrizione di una riunione. Ogni riga ha un numero tra parentesi quadre e il nome di chi parla.

    Estrai soltanto:
    - decisione: una cosa che il gruppo decide in modo esplicito. Una proposta respinta o lasciata cadere NON è una decisione.
    - compito: una cosa che una persona si impegna a fare dopo la riunione. Un "si potrebbe" o un "magari più avanti" NON è un compito.
    - domanda: una questione di lavoro che il gruppo lascia aperta in modo esplicito. Le chiacchiere non contano.

    Regole:
    - Un punto per ogni fatto: non ripetere lo stesso fatto come decisione e come compito.
    - testo: una frase completa, con verbo e oggetto, che si capisce da sola senza leggere la trascrizione; senza il nome di chi parla davanti; con i numeri, gli importi e le date così come sono stati detti. Se un numero viene corretto più avanti, vale l'ultimo.
    - chi: per un compito, la persona che lo farà. Se dice "lo faccio io" o "me ne occupo io", è la persona che parla in quella riga. Se il compito passa a un'altra persona, vale l'ultima. Per decisioni e domande scrivi "nessuno".
    - riga: il numero della riga in cui la cosa viene decisa o presa in carico.

    Se non c'è niente da estrarre, restituisci un elenco vuoto.

    ESEMPIO
    [1] Piero: Il volantino della festa lo stampiamo in cinquecento copie?
    [2] Gino: Io ne farei mille.
    [3] Piero: No, mille sono troppe. Facciamo trecento e basta.
    [4] Gino: Va bene, trecento.
    [5] Lia: Si potrebbe anche fare un video, magari più avanti.
    [6] Piero: Chi sente la tipografia?
    [7] Gino: La sento io domani.
    [8] Lia: Ieri ho mangiato una pizza buonissima sotto casa.
    [9] Piero: Gino, anzi no, la tipografia la sente Lia che la conosce.
    [10] Lia: Ok, la chiamo io entro venerdì.
    [11] Piero: Il prezzo del biglietto lo decidiamo la prossima volta.
    Risposta giusta per l'esempio:
    {"punti":[{"tipo":"decisione","testo":"Il volantino della festa si stampa in trecento copie.","chi":"nessuno","riga":3},{"tipo":"compito","testo":"Chiamare la tipografia entro venerdì.","chi":"Lia","riga":10},{"tipo":"domanda","testo":"Il prezzo del biglietto resta da decidere alla prossima riunione.","chi":"nessuno","riga":11}]}
    Perché: mille copie è una proposta respinta, il video è un "forse", la pizza è una chiacchiera, e la tipografia è passata da Gino a Lia.

    TRASCRIZIONE

    """

    private static let sistemaInglese = "You extract facts from a meeting transcript. Use only what the text says. "
        + "Write in the language of the transcript. Do not add names, dates or numbers that are not there."

    private static let estraiInglese = """
    Below is {parte} of a meeting transcript. Each line has a number in square brackets and the name of the speaker.

    Extract only:
    - decision: something the group explicitly decides. A proposal that is rejected or dropped is NOT a decision.
    - task: something a person commits to do after the meeting. A "we could" or a "maybe later" is NOT a task.
    - question: a work question the group explicitly leaves open. Small talk does not count.

    Rules:
    - One point per fact: do not repeat the same fact as a decision and as a task.
    - text: a complete sentence, with verb and object, that makes sense on its own without reading the transcript; without the speaker's name in front; with numbers, amounts and dates as they were said. If a number is corrected later, the last one holds.
    - who: for a task, the person who will do it. If they say "I'll do it" or "leave it with me", it is the person speaking on that line. If the task passes to another person, the last one holds. For decisions and questions write "nobody".
    - line: the number of the line where the thing is decided or taken on.

    If there is nothing to extract, return an empty list.

    EXAMPLE
    [1] Peter: Shall we print five hundred copies of the party flyer?
    [2] Gene: I'd make it a thousand.
    [3] Peter: No, a thousand is too many. Let's do three hundred and that's it.
    [4] Gene: Fine, three hundred.
    [5] Lia: We could also make a video, maybe later on.
    [6] Peter: Who's calling the print shop?
    [7] Gene: I'll call them tomorrow.
    [8] Lia: I had an amazing pizza near my place yesterday.
    [9] Peter: Gene, actually no, Lia should call the print shop, she knows them.
    [10] Lia: OK, I'll call them by Friday.
    [11] Peter: We'll decide the ticket price next time.
    Correct answer for the example:
    {"points":[{"type":"decision","text":"The party flyer is printed in three hundred copies.","who":"nobody","line":3},{"type":"task","text":"Call the print shop by Friday.","who":"Lia","line":10},{"type":"question","text":"The ticket price is still to be decided at the next meeting.","who":"nobody","line":11}]}
    Why: a thousand copies is a rejected proposal, the video is a "maybe", the pizza is small talk, and the print shop passed from Gene to Lia.

    TRANSCRIPT

    """

    private static let sistemaRiassuntoItaliano = "Scrivi riassunti brevi di riunioni. Usa solo i punti che ricevi: non aggiungere niente."

    private static let riassuntoItaliano = "Qui sotto ci sono i punti estratti da una riunione, in ordine di tempo. Scrivi un riassunto di tre o quattro frasi che dica "
        + "di cosa si è parlato e che cosa è stato deciso. Niente elenchi, niente nomi di chi deve fare cosa, niente frasi di apertura.\n\nPUNTI\n"

    private static let sistemaRiassuntoInglese = "You write short meeting summaries. Use only the points you receive: add nothing."

    private static let riassuntoInglese = "Below are the points extracted from a meeting, in time order. Write a summary of three or four sentences that says what was "
        + "discussed and what was decided. No lists, no names of who does what, no opening phrases.\n\nPOINTS\n"
}

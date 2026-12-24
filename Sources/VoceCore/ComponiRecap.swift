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

    /// What one request looks for in a chunk. Two requests a chunk: asked for everything at once the model files
    /// nearly every line under one kind and loses the tasks.
    public enum Cerca: Sendable, CaseIterable {
        /// Tasks, decisions and open questions.
        case esiti
        /// The key points of the discussion.
        case punti
    }

    /// Most key points one chunk may give.
    static let puntiPerPezzo = 6

    /// The request that reads one chunk. `nomi` are the speakers of the whole meeting.
    public static func domanda(pezzo: [TestoRiunione.Riga], parte: Int, di totale: Int, nomi: [String], lingua: LinguaRecap,
                               cerca: Cerca) -> DomandaRecap {
        let elenco = parlate(pezzo).map { "[\($0.id)] \($0.chi ?? ""): \($0.testo)" }.joined(separator: "\n")
        let italiano = lingua == .italiano
        let quale = italiano ? (totale == 1 ? "il testo" : "la parte \(parte) di \(totale)") : (totale == 1 ? "the whole" : "part \(parte) of \(totale)")
        let richiesta: String
        switch cerca {
        case .esiti: richiesta = italiano ? esitiItaliano : esitiInglese
        case .punti: richiesta = italiano ? puntiItaliano : puntiInglese
        }
        let scritta = richiesta.replacingOccurrences(of: "{parte}", with: quale)
            .replacingOccurrences(of: "{massimo}", with: String(puntiPerPezzo))
        return DomandaRecap(sistema: italiano ? sistemaItaliano : sistemaInglese, richiesta: scritta + elenco,
                            schema: schema(cerca, nomi: nomi, lingua: lingua), massimo: 1500, temperatura: 0)
    }

    /// The points in the model's answer to `domanda`, each tied to a line of the chunk and checked in code.
    public static func punti(dalla risposta: String, pezzo: [TestoRiunione.Riga], lingua: LinguaRecap) -> [PuntoRecap] {
        let righe = parlate(pezzo)
        guard !righe.isEmpty else { return [] }
        // Both sets of keys are accepted whatever the language: the model doesn't always follow the one of the request.
        return (voci(in: risposta) ?? []).compactMap { punto(da: $0.voce, elenco: $0.tipo, righe: righe) }
    }

    /// False when an answer holds no list, not even an empty one, and no single whole entry: the model
    /// lost its way, which is not the same as a meeting with nothing to note.
    public static func siLegge(_ risposta: String) -> Bool { voci(in: risposta) != nil }

    /// The points of every chunk in time order, without the repeats the overlap and the two requests bring.
    public static func unisci(_ punti: [PuntoRecap]) -> [PuntoRecap] {
        var unici: [PuntoRecap] = []
        // Tasks, decisions and questions go first: a key point that only says one of them again is the one to drop.
        for punto in inOrdine(punti.filter { $0.tipo != .punto }) + inOrdine(punti.filter { $0.tipo == .punto }) {
            guard let doppio = unici.firstIndex(where: { ripete(punto, $0) }) else {
                unici.append(punto)
                continue
            }
            // The same task said again later with another name: the last one holds.
            if punto.tipo == .compito, punto.chi != unici[doppio].chi { unici[doppio] = punto }
        }
        // A later task that took the place of an earlier one goes back to its own time.
        return inOrdine(unici)
    }

    /// How many key points a meeting keeps: about one every two minutes, never fewer than eight nor more than sixteen.
    public static func tetto(secondi: TimeInterval) -> Int { max(8, min(16, Int(secondi / 120))) }

    /// The request that picks the key points worth keeping, or nil when there are few enough already.
    /// The model only chooses among key points: asked to prune tasks and decisions too, it threw away real ones.
    public static func domandaScelta(_ punti: [PuntoRecap], tetto: Int, lingua: LinguaRecap) -> DomandaRecap? {
        let chiave = punti.filter { $0.tipo == .punto }
        guard chiave.count > tetto else { return nil }
        let italiano = lingua == .italiano
        let elenco = chiave.enumerated().map { "\($0.offset + 1) · \(minuto($0.element.secondi)) · \($0.element.testo)" }.joined(separator: "\n")
        let richiesta = (italiano ? sceltaItaliano : sceltaInglese).replacingOccurrences(of: "{massimo}", with: String(tetto))
        let campo = italiano ? "tieni" : "keep"
        let schema = #"{"type":"object","properties":{""# + campo + #"":{"type":"array","items":{"type":"integer"}}},"required":[""# + campo + #""]}"#
        return DomandaRecap(sistema: italiano ? sistemaSceltaItaliano : sistemaSceltaInglese, richiesta: richiesta + elenco,
                            schema: Data(schema.utf8), massimo: 300, temperatura: 0)
    }

    /// `punti` without the key points the model left out. Unchanged when the answer is no real choice.
    public static func scelti(dalla risposta: String, tra punti: [PuntoRecap], tetto: Int) -> [PuntoRecap] {
        let chiave = punti.filter { $0.tipo == .punto }
        guard let letto = oggettoLargo(risposta), let numeri = (letto["tieni"] ?? letto["keep"]) as? [Any] else { return punti }
        var tenuti: [Int] = []
        for numero in numeri {
            if let n = intero(numero), (1...chiave.count).contains(n), !tenuti.contains(n) { tenuti.append(n) }
        }
        // Fewer than half of what was asked: the model did not choose, it gave up.
        guard tenuti.count >= tetto / 2 else { return punti }
        let restano = Set(tenuti.prefix(tetto).map { chiave[$0 - 1].id })
        return punti.filter { $0.tipo != .punto || restano.contains($0.id) }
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

    /// True when `punto` says again what `tenuto`, already kept, says.
    private static func ripete(_ punto: PuntoRecap, _ tenuto: PuntoRecap) -> Bool {
        let inDueSensi = max(somiglia(punto.testo, tenuto.testo), somiglia(tenuto.testo, punto.testo))
        switch (punto.tipo, tenuto.tipo) {
        case (.punto, .punto), (.compito, .compito): return inDueSensi > 0.6
        // A key point that holds the words of a task or of a decision adds nothing to it.
        case (.punto, .compito), (.punto, .decisione): return somiglia(tenuto.testo, punto.testo) > 0.6
        // Two decisions far apart with the same words may be one that was changed: both stay.
        case (.decisione, .decisione), (.domanda, .domanda):
            return somiglia(punto.testo, tenuto.testo) > 0.6 && abs(tenuto.riga - punto.riga) <= 2
        default: return false
        }
    }

    private static func minuto(_ secondi: TimeInterval) -> String {
        let interi = Int(secondi)
        return String(format: "%02d:%02d", interi / 60, interi % 60)
    }

    // MARK: answers

    /// The lists an answer may hold and the kind each gives its entries, in the order they are read.
    private static let elenchi: [(chiave: String, tipo: PuntoRecap.Tipo)] = [
        ("compiti", .compito), ("tasks", .compito), ("decisioni", .decisione), ("decisions", .decisione),
        ("domande", .domanda), ("questions", .domanda), ("punti", .punto), ("points", .punto),
    ]

    /// The entries of an answer with the kind of the list they sit in, from an answer that is whole, wrapped in
    /// other words, or cut short. Nil if there is nothing to read.
    private static func voci(in risposta: String) -> [(tipo: PuntoRecap.Tipo, voce: [String: Any])]? {
        if let letto = oggettoLargo(risposta) {
            var trovate: [(tipo: PuntoRecap.Tipo, voce: [String: Any])] = []
            var unElenco = false
            for (chiave, tipo) in elenchi {
                guard let elenco = letto[chiave] as? [Any] else { continue }
                unElenco = true
                trovate += elenco.compactMap { $0 as? [String: Any] }.map { (tipo, $0) }
            }
            return unElenco ? trovate : nil
        }
        // An answer cut in half: keep the entries that were closed, each under the last list opened before it.
        guard let inizio = risposta.firstIndex(of: "[") else { return nil }
        let aperti = risposta.matches(of: #/"(\w+)"\s*:\s*\[/#).compactMap { trovato in
            elenchi.first { $0.chiave == trovato.output.1 }.map { (dove: trovato.range.lowerBound, tipo: $0.tipo) }
        }
        let chiuse = risposta[inizio...].matches(of: #/\{[^{}]*\}/#).compactMap { trovato -> (tipo: PuntoRecap.Tipo, voce: [String: Any])? in
            guard let voce = oggetto(String(trovato.output)) else { return nil }
            return (aperti.last { $0.dove < trovato.range.lowerBound }?.tipo ?? .punto, voce)
        }
        return chiuse.isEmpty ? nil : chiuse
    }

    private static func oggetto(_ testo: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(testo.utf8))) as? [String: Any]
    }

    /// The JSON object of an answer, also when the model wrote words around it.
    private static func oggettoLargo(_ risposta: String) -> [String: Any]? {
        if let letto = oggetto(risposta) { return letto }
        guard let apre = risposta.firstIndex(of: "{"), let chiude = risposta.lastIndex(of: "}"), apre < chiude else { return nil }
        return oggetto(String(risposta[apre...chiude]))
    }

    /// One point of the answer, or nil when it has no text, no line, or nothing in the chunk to tie it to.
    /// `elenco` is the kind of the list it came in; an entry of the points list may name a kind of its own.
    private static func punto(da voce: [String: Any], elenco: PuntoRecap.Tipo, righe: [TestoRiunione.Riga]) -> PuntoRecap? {
        var tipo = elenco
        if elenco == .punto, let detto = (voce["tipo"] ?? voce["type"]) as? String {
            guard let suo = tipi[detto] else { return nil }
            tipo = suo
        }
        guard let scritto = (voce["testo"] ?? voce["text"]) as? String, let dichiarata = intero(voce["riga"] ?? voce["line"]) else { return nil }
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
        // A point written in the model's own words often draws on several lines: together they may hold what no single one does.
        if let qui, somiglia(testo, righe[attorno(qui, in: righe)].map(\.testo).joined(separator: " ")) >= 0.5 { return (qui, true) }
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
        "decisione": .decisione, "compito": .compito, "domanda": .domanda, "punto": .punto,
        "decision": .decisione, "task": .compito, "question": .domanda, "point": .punto,
    ]

    private static func nome(_ tipo: PuntoRecap.Tipo, lingua: LinguaRecap) -> String {
        guard lingua == .inglese else { return tipo.rawValue }
        switch tipo {
        case .decisione: return "decision"
        case .compito: return "task"
        case .domanda: return "question"
        case .punto: return "point"
        }
    }

    /// Written by hand and not from a dictionary: the model writes lists and fields in the schema's order. Tasks come
    /// first because they are what it loses most easily, and a task needs its text before it picks a person and a line.
    private static func schema(_ cerca: Cerca, nomi: [String], lingua: LinguaRecap) -> Data? {
        let italiano = lingua == .italiano
        let testo = italiano ? "testo" : "text", chi = italiano ? "chi" : "who", riga = italiano ? "riga" : "line"
        func voce(persone: String?) -> String {
            var campi = #"""# + testo + #"":{"type":"string"},"#
            var richiesti = [testo]
            if let persone {
                campi += #"""# + chi + #"":{"type":"string","enum":"# + persone + "},"
                richiesti.append(chi)
            }
            campi += #"""# + riga + #"":{"type":"integer"}"#
            richiesti.append(riga)
            return #"{"type":"object","properties":{"# + campi + #"},"required":[""# + richiesti.joined(separator: #"",""#) + #""]}"#
        }
        func radice(_ liste: [(nome: String, voce: String)]) -> Data {
            let proprieta = liste.map { #"""# + $0.nome + #"":{"type":"array","items":"# + $0.voce + "}" }.joined(separator: ",")
            let richieste = liste.map { #"""# + $0.nome + #"""# }.joined(separator: ",")
            return Data((#"{"type":"object","properties":{"# + proprieta + #"},"required":["# + richieste + "]}").utf8)
        }
        switch cerca {
        case .punti:
            return radice([(italiano ? "punti" : "points", voce(persone: nil))])
        case .esiti:
            guard let dati = try? JSONSerialization.data(withJSONObject: nomi.sorted() + [italiano ? "nessuno" : "nobody"]) else { return nil }
            return radice([
                (italiano ? "compiti" : "tasks", voce(persone: String(decoding: dati, as: UTF8.self))),
                (italiano ? "decisioni" : "decisions", voce(persone: nil)),
                (italiano ? "domande" : "questions", voce(persone: nil)),
            ])
        }
    }

    // MARK: requests
    // Measured on a bench exactly as written: a changed word changes the results. Every request that asks for JSON
    // shows the JSON it wants: without that the model starts thinking aloud and the answer comes back empty.

    private static let sistemaItaliano = "Scrivi il verbale di una riunione a partire dalla sua trascrizione automatica. La trascrizione è parlato grezzo: frasi spezzate, ripetizioni, parole sbagliate dalla macchina. Tu scrivi in italiano pulito e con parole tue, come una persona che c'era e prende appunti per chi non c'era. Usa solo ciò che è stato detto: non aggiungere nomi, date o numeri che non ci sono."

    private static let esitiItaliano = """
    Qui sotto c'è {parte} della trascrizione di una riunione. Ogni riga ha un numero tra parentesi quadre e il nome di chi parla.

    Cerca soltanto tre cose. Nel parlato sono dette alla buona e si perdono facilmente: leggi con attenzione ogni battuta.
    - compiti: una cosa che una persona si impegna a fare dopo la riunione, o che le viene affidata e accetta. Vale anche detta alla buona: «lo guardo io e ti dico», «ci penso io», «te lo mando stasera». Un «si potrebbe» o un «magari più avanti» NON è un compito.
    - decisioni: una cosa su cui il gruppo si mette d'accordo. Una proposta respinta, lasciata cadere o ribaltata più avanti NON è una decisione: vale l'ultima parola.
    - domande: una questione di lavoro che resta senza risposta. Una domanda che riceve risposta NON va scritta.

    Regole:
    - Non copiare le frasi della trascrizione. Ogni testo è una frase nuova, completa e corretta, che si capisce da sola senza leggere la trascrizione.
    - Numeri, importi e date così come sono stati detti. Se un numero viene corretto più avanti, vale l'ultimo.
    - riga: il numero della riga in cui la cosa viene detta o chiusa.
    - chi: la persona che farà il compito. Se dice «lo faccio io», è la persona che parla in quella riga. Se il compito passa a un'altra persona, vale l'ultima. Se non si capisce chi, scrivi "nessuno".
    - Un fatto, una voce sola. Saluti, problemi di audio e chiacchiere non contano.

    Se di un tipo non c'è niente, lascia il suo elenco vuoto.

    ESEMPIO
    [1] Piero: allora il volantino della festa cioè io pensavo di stamparne che ne so cinquecento
    [2] Gino: Sì sì
    [3] Gino: no ma io ne farei mille perché l'anno scorso sono finiti subito ti ricordi che
    [4] Piero: mille sono troppe dai costano un botto facciamo trecento e basta tanto poi lo mettiamo anche online
    [5] Gino: Va bene trecento
    [6] Lia: si potrebbe anche fare un video magari più avanti
    [7] Piero: e la tipografia chi la sente
    [8] Gino: la sento io domani
    [9] Piero: no aspetta Gino falla sentire a Lia che li conosce
    [10] Lia: Ok li chiamo io entro venerdì
    [11] Gino: ma quanto ci hanno chiesto l'anno scorso per la sala
    [12] Lia: quattrocento euro mi pare sì quattrocento
    [13] Gino: ah e le sedie le porto io col furgone
    [14] Piero: il prezzo del biglietto lo vediamo la prossima volta
    Risposta giusta per l'esempio:
    {"compiti":[{"testo":"Chiamare la tipografia entro venerdì.","chi":"Lia","riga":10},{"testo":"Portare le sedie con il furgone.","chi":"Gino","riga":13}],"decisioni":[{"testo":"Il volantino della festa si stampa in trecento copie e si mette anche online.","riga":4}],"domande":[{"testo":"Il prezzo del biglietto è ancora da decidere.","riga":14}]}
    Perché: le mille copie sono una proposta respinta, il video è un «magari», la tipografia è passata da Gino a Lia, e la domanda sul costo della sala ha avuto risposta.

    TRASCRIZIONE

    """

    private static let puntiItaliano = """
    Qui sotto c'è {parte} della trascrizione di una riunione. Ogni riga ha un numero tra parentesi quadre e il nome di chi parla.

    Scrivi i punti chiave della discussione per chi non c'era: le conclusioni, i dati, i problemi emersi, le proposte, le posizioni delle persone. Non scrivere chi deve fare cosa: quello è già stato raccolto a parte.

    Regole:
    - Non copiare le frasi della trascrizione. Ogni testo è una frase nuova, completa e corretta, che si capisce da sola senza leggere la trascrizione.
    - Numeri, importi e date così come sono stati detti. Se un numero viene corretto più avanti, vale l'ultimo.
    - riga: il numero della riga in cui la cosa viene detta o chiusa.
    - Pochi punti e buoni: al massimo {massimo} per questa parte, i più importanti. Saluti, problemi di audio e chiacchiere non contano.
    - Un fatto, un punto solo.

    Se non c'è niente da scrivere, restituisci un elenco vuoto.

    ESEMPIO
    [1] Piero: allora il volantino della festa cioè io pensavo di stamparne che ne so cinquecento
    [2] Gino: Sì sì
    [3] Gino: no ma io ne farei mille perché l'anno scorso sono finiti subito ti ricordi che
    [4] Piero: mille sono troppe dai costano un botto facciamo trecento e basta tanto poi lo mettiamo anche online
    [5] Gino: Va bene trecento
    [6] Gino: ma quanto ci hanno chiesto l'anno scorso per la sala
    [7] Lia: quattrocento euro mi pare sì quattrocento
    [8] Lia: ieri ho mangiato una pizza pazzesca sotto casa
    Risposta giusta per l'esempio:
    {"punti":[{"testo":"L'anno scorso i volantini sono finiti subito, ma stamparne mille costerebbe troppo: se ne stampano trecento e il volantino va anche online.","riga":4},{"testo":"L'anno scorso la sala è costata quattrocento euro.","riga":7}]}

    TRASCRIZIONE

    """

    private static let sistemaInglese = "Write the minutes of a meeting from its automatic transcript. The transcript is raw speech: broken sentences, repetitions, words the machine got wrong. You write in clean English and in your own words, like someone who was there taking notes for those who were not. Use only what was said: do not add names, dates or numbers that are not there."

    private static let esitiInglese = """
    Below is {parte} of a meeting transcript. Each line has a number in square brackets and the name of the speaker.

    Look for three things only. In speech they are said loosely and are easy to miss: read every line with care.
    - tasks: something a person commits to do after the meeting, or is given and accepts. It counts even when said loosely: "I'll have a look and tell you", "leave it with me", "I'll send it tonight". A "we could" or a "maybe later" is NOT a task.
    - decisions: something the group agrees on. A proposal that is rejected, dropped or overturned later is NOT a decision: the last word holds.
    - questions: a work question left without an answer. A question that gets an answer must NOT be written.

    Rules:
    - Do not copy sentences from the transcript. Each text is a new sentence, complete and correct, that makes sense on its own without reading the transcript.
    - Numbers, amounts and dates as they were said. If a number is corrected later, the last one holds.
    - line: the number of the line where the thing is said or settled.
    - who: the person who will do the task. If they say "I'll do it", it is the person speaking on that line. If the task passes to another person, the last one holds. If it is not clear who, write "nobody".
    - One fact, one entry. Greetings, audio problems and small talk do not count.

    If there is nothing of one kind, leave its list empty.

    EXAMPLE
    [1] Peter: so the party flyer I mean I was thinking we print like I don't know five hundred
    [2] Gene: Yeah yeah
    [3] Gene: no but I'd do a thousand because last year they ran out straight away remember that
    [4] Peter: a thousand is too many come on they cost a fortune let's do three hundred and that's it we're putting it online anyway
    [5] Gene: Fine three hundred
    [6] Lia: we could also make a video maybe later on
    [7] Peter: and who's calling the print shop
    [8] Gene: I'll call them tomorrow
    [9] Peter: no wait Gene let Lia call them she knows them
    [10] Lia: Ok I'll call them by Friday
    [11] Gene: how much did they ask us for the hall last year
    [12] Lia: four hundred I think yes four hundred
    [13] Gene: oh and I'll bring the chairs in the van
    [14] Peter: the ticket price we'll look at next time
    Correct answer for the example:
    {"tasks":[{"text":"Call the print shop by Friday.","who":"Lia","line":10},{"text":"Bring the chairs in the van.","who":"Gene","line":13}],"decisions":[{"text":"The party flyer is printed in three hundred copies and also goes online.","line":4}],"questions":[{"text":"The ticket price is still to be decided.","line":14}]}
    Why: a thousand copies is a rejected proposal, the video is a "maybe", the print shop passed from Gene to Lia, and the question about the cost of the hall got an answer.

    TRANSCRIPT

    """

    private static let puntiInglese = """
    Below is {parte} of a meeting transcript. Each line has a number in square brackets and the name of the speaker.

    Write the key points of the discussion for someone who was not there: the conclusions, the figures, the problems that came up, the proposals, where people stand. Do not write who has to do what: that has already been collected separately.

    Rules:
    - Do not copy sentences from the transcript. Each text is a new sentence, complete and correct, that makes sense on its own without reading the transcript.
    - Numbers, amounts and dates as they were said. If a number is corrected later, the last one holds.
    - line: the number of the line where the thing is said or settled.
    - Few points and good ones: at most {massimo} for this part, the most important. Greetings, audio problems and small talk do not count.
    - One fact, one point.

    If there is nothing to write, return an empty list.

    EXAMPLE
    [1] Peter: so the party flyer I mean I was thinking we print like I don't know five hundred
    [2] Gene: Yeah yeah
    [3] Gene: no but I'd do a thousand because last year they ran out straight away remember that
    [4] Peter: a thousand is too many come on they cost a fortune let's do three hundred and that's it we're putting it online anyway
    [5] Gene: Fine three hundred
    [6] Gene: how much did they ask us for the hall last year
    [7] Lia: four hundred I think yes four hundred
    [8] Lia: I had an amazing pizza near my place yesterday
    Correct answer for the example:
    {"points":[{"text":"Last year the flyers ran out straight away, but a thousand would cost too much: three hundred are printed and the flyer also goes online.","line":4},{"text":"Last year the hall cost four hundred.","line":7}]}

    TRANSCRIPT

    """

    private static let sistemaSceltaItaliano = "Sei il redattore del verbale di una riunione. Ricevi ciò che è stato annotato, in ordine di tempo, e scegli che cosa resta nel verbale finale. Non riscrivi niente: scegli soltanto."

    private static let sceltaItaliano = """
    Qui sotto ci sono i punti annotati durante una riunione, in ordine di tempo. Ogni riga: numero, minuto, testo.

    Scegli i {massimo} punti più importanti per chi non c'era: conclusioni, dati, problemi, proposte. Lascia fuori chiacchiere, battute e i punti che ripetono un altro punto.

    Rispondi con un oggetto JSON fatto così: {"tieni":[1,2,5]}

    PUNTI

    """

    private static let sistemaSceltaInglese = "You are the editor of the minutes of a meeting. You receive what was noted, in time order, and you choose what stays in the final minutes. You rewrite nothing: you only choose."

    private static let sceltaInglese = """
    Below are the points noted during a meeting, in time order. Each line: number, minute, text.

    Choose the {massimo} most important points for someone who was not there: conclusions, figures, problems, proposals. Leave out small talk, jokes and points that repeat another point.

    Answer with a JSON object like this: {"keep":[1,2,5]}

    POINTS

    """

    private static let sistemaRiassuntoItaliano = "Scrivi riassunti brevi di riunioni. Usa solo i punti che ricevi: non aggiungere niente."

    private static let riassuntoItaliano = "Qui sotto ci sono i punti estratti da una riunione, in ordine di tempo. Scrivi un riassunto di tre o quattro frasi che dica "
        + "di cosa si è parlato e che cosa è stato deciso. Niente elenchi, niente nomi di chi deve fare cosa, niente frasi di apertura.\n\nPUNTI\n"

    private static let sistemaRiassuntoInglese = "You write short meeting summaries. Use only the points you receive: add nothing."

    private static let riassuntoInglese = "Below are the points extracted from a meeting, in time order. Write a summary of three or four sentences that says what was "
        + "discussed and what was decided. No lists, no names of who does what, no opening phrases.\n\nPOINTS\n"
}

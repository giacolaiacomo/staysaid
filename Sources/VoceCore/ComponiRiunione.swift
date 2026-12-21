import Foundation

/// Dalle parole e dai turni alle battute, e dalle battute al file Markdown.
public enum ComponiRiunione {
    /// Una parola già ripulita, con la forma normalizzata per i confronti.
    private struct Voce {
        var parola: Parola
        var norma: String
        /// Parti normalizzate: «non-disclosure» vale «non» e «disclosure».
        var parti: [String]
        var chiudeFrase: Bool { parola.testo.last.map { ".?!".contains($0) } ?? false }
    }

    // MARK: Battute

    /// `turni` nil: separazione delle voci non disponibile, gli altri diventano `.altri`.
    public static func battute(tu: [Parola], altri: [Parola], turni: [Turno]?) -> [Battuta] {
        let vociAltri = prepara(altri)
        let vociTu = senzaEco(prepara(tu), altri: vociAltri)
        let parlantiAltri = assegnaParlanti(vociAltri, turni: turni)

        let gruppiTu = gruppi(vociTu.map { ($0.parola, Parlante.tu) })
        let gruppiAltri = gruppi(zip(vociAltri, parlantiAltri).map { ($0.parola, $1) })
        let delTu = spezza(gruppiTu, dove: gruppiAltri.map(battuta))
        let degliAltri = spezza(gruppiAltri, dove: gruppiTu.map(battuta))

        // Ordine per inizio (o per ripresa dopo un intervento); a parità prima gli altri.
        let tutte = degliAltri.map { ($0.0, $0.1, 0) } + delTu.map { ($0.0, $0.1, 1) }
        return tutte.enumerated()
            .sorted { a, b in
                if a.element.1 != b.element.1 { return a.element.1 < b.element.1 }
                if a.element.2 != b.element.2 { return a.element.2 < b.element.2 }
                return a.offset < b.offset
            }
            .map { $0.element.0 }
    }

    private static func normalizza(_ testo: String) -> String {
        String(testo.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Toglie le parole vuote e ordina per inizio.
    private static func prepara(_ parole: [Parola]) -> [Voce] {
        parole.enumerated()
            .filter { !$0.element.testo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.element.inizio != $1.element.inizio ? $0.element.inizio < $1.element.inizio : $0.offset < $1.offset }
            .map {
                let testo = $0.element.testo.trimmingCharacters(in: .whitespacesAndNewlines)
                return Voce(parola: Parola(inizio: $0.element.inizio, fine: $0.element.fine, testo: testo), norma: normalizza(testo),
                            parti: testo.split(separator: "-").map { normalizza(String($0)) }.filter { !$0.isEmpty })
            }
    }

    // MARK: Eco

    /// Toglie dal microfono i gruppi che ripetono ciò che dicono gli altri.
    private static func senzaEco(_ tu: [Voce], altri: [Voce]) -> [Voce] {
        guard !tu.isEmpty, !altri.isEmpty else { return tu }
        let inizi = altri.map(\.parola.inizio)

        // C'è una parola uguale di `altri` che comincia entro `margine` secondi?
        func corrisponde(_ voce: Voce, margine: TimeInterval) -> Bool {
            var basso = 0, alto = inizi.count
            let da = voce.parola.inizio - margine
            while basso < alto {
                let medio = (basso + alto) / 2
                if inizi[medio] < da { basso = medio + 1 } else { alto = medio }
            }
            var i = basso
            let a = voce.parola.inizio + margine
            while i < altri.count, inizi[i] <= a {
                if altri[i].norma == voce.norma || altri[i].parti.contains(voce.norma) { return true }
                i += 1
            }
            return false
        }

        var risultato: [Voce] = []
        risultato.reserveCapacity(tu.count)
        var inizioGruppo = 0
        while inizioGruppo < tu.count {
            var fineGruppo = inizioGruppo + 1
            while fineGruppo < tu.count, tu[fineGruppo].parola.inizio - tu[fineGruppo - 1].parola.fine <= 1 { fineGruppo += 1 }
            let gruppo = tu[inizioGruppo..<fineGruppo]
            let conTesto = gruppo.filter { !$0.norma.isEmpty }
            var eco = false
            if conTesto.count >= 3 {
                let uguali = conTesto.filter { corrisponde($0, margine: 1.2) }.count
                eco = uguali * 100 >= conTesto.count * 70
            } else if !conTesto.isEmpty {
                eco = conTesto.allSatisfy { corrisponde($0, margine: 0.4) }
            }
            if !eco {
                // Dentro un gruppo vero può esserci un pezzo di eco attaccato senza pausa: 4 o più parole di fila
                // uguali a quelle degli altri entro 1,2 s si tolgono.
                var tratto: [Voce] = []
                for voce in gruppo {
                    if !voce.norma.isEmpty, corrisponde(voce, margine: 1.2) {
                        tratto.append(voce)
                    } else {
                        if tratto.count < 4 { risultato.append(contentsOf: tratto) }
                        tratto = []
                        risultato.append(voce)
                    }
                }
                if tratto.count < 4 { risultato.append(contentsOf: tratto) }
            }
            inizioGruppo = fineGruppo
        }
        return risultato
    }

    // MARK: Persone

    private static func assegnaParlanti(_ voci: [Voce], turni: [Turno]?) -> [Parlante] {
        guard let turni, !turni.isEmpty, !voci.isEmpty else { return Array(repeating: .altri, count: voci.count) }
        let validi = senzaFantasmi(turni).sorted { $0.inizio < $1.inizio }
        let trovate = persone(voci, turni: validi)
        guard trovate.contains(where: { $0 != nil }) else { return Array(repeating: .altri, count: voci.count) }

        // Senza turno: la persona della parola precedente, altrimenti della successiva.
        var risolte = trovate
        var ultima: Int?
        for i in risolte.indices {
            if let p = risolte[i] { ultima = p } else { risolte[i] = ultima }
        }
        var prossima: Int?
        for i in risolte.indices.reversed() {
            if let p = risolte[i] { prossima = p } else { risolte[i] = prossima }
        }
        var finali = risolte.map { $0 ?? 0 }
        senzaSfarfallio(voci, &finali)
        // Prima i pezzetti in mezzo alla frase di una persona sola: lasciati lì sposterebbero il cambio di voce
        // dalla parte sbagliata. Dopo lo spostamento, tutti.
        senzaFrammenti(voci, &finali, soloInMezzo: true)
        accostaAlleFrasi(voci, &finali)
        senzaFrammenti(voci, &finali, soloInMezzo: false)
        senzaPocheParole(voci, &finali)

        var numeri: [Int: Int] = [:]
        return finali.map { p in
            if let n = numeri[p] { return .persona(n) }
            let n = numeri.count + 1
            numeri[p] = n
            return .persona(n)
        }
    }

    /// Chi parla meno di 5 secondi e meno del 2% del parlato si toglie, salvo che resti una persona sola o nessuna.
    private static func senzaFantasmi(_ turni: [Turno]) -> [Turno] {
        var totali: [Int: TimeInterval] = [:]
        for t in turni { totali[t.persona, default: 0] += max(0, t.fine - t.inizio) }
        let complessivo = totali.values.reduce(0, +)
        let fantasmi = Set(totali.filter { $0.value < 5 && $0.value < complessivo * 0.02 }.keys)
        guard !fantasmi.isEmpty, totali.count - fantasmi.count > 1 else { return turni }
        return turni.filter { !fantasmi.contains($0.persona) }
    }

    /// Per ogni parola, la persona del turno che ne contiene il punto medio (tolleranza 0,3 s).
    private static func persone(_ voci: [Voce], turni: [Turno]) -> [Int?] {
        let tolleranza = 0.3
        var massimoFine: [TimeInterval] = []
        var corrente = -Double.infinity
        for t in turni { corrente = max(corrente, t.fine); massimoFine.append(corrente) }

        return voci.map { voce in
            let medio = (voce.parola.inizio + voce.parola.fine) / 2
            // Primo turno che comincia troppo tardi per contenere il punto medio.
            var basso = 0, alto = turni.count
            while basso < alto {
                let m = (basso + alto) / 2
                if turni[m].inizio - tolleranza <= medio { basso = m + 1 } else { alto = m }
            }
            var migliore: Int?
            var fuori = Double.infinity
            var distanza = Double.infinity
            var j = basso - 1
            while j >= 0, massimoFine[j] + tolleranza >= medio {
                let t = turni[j]
                if t.fine + tolleranza >= medio {
                    // Prima il turno che contiene davvero la parola, poi il centro piu' vicino: altrimenti al confine
                    // un turno breve ruberebbe parole a uno lungo.
                    let f = max(0, t.inizio - medio, medio - t.fine)
                    let d = abs(medio - (t.inizio + t.fine) / 2)
                    if f < fuori || (f == fuori && d <= distanza) { fuori = f; distanza = d; migliore = t.persona }
                }
                j -= 1
            }
            return migliore
        }
    }

    /// Una o due parole di B tra parole di A, con meno di 0,3 s di pausa da entrambi i lati, tornano ad A.
    private static func senzaSfarfallio(_ voci: [Voce], _ persone: inout [Int]) {
        guard persone.count >= 3 else { return }
        // Sequenze consecutive della stessa persona: (persona, primo, ultimo).
        var tratti: [(persona: Int, primo: Int, ultimo: Int)] = []
        for i in persone.indices {
            if let l = tratti.last, l.persona == persone[i] { tratti[tratti.count - 1].ultimo = i } else { tratti.append((persone[i], i, i)) }
        }
        guard tratti.count >= 3 else { return }

        var unito: [(persona: Int, primo: Int, ultimo: Int)] = [tratti[0]]
        var k = 1
        while k < tratti.count {
            let t = tratti[k]
            if k + 1 < tratti.count, let prec = unito.last, tratti[k + 1].persona == prec.persona, t.ultimo - t.primo < 2 {
                let primaPausa = voci[t.primo].parola.inizio - voci[prec.ultimo].parola.fine
                let dopoPausa = voci[tratti[k + 1].primo].parola.inizio - voci[t.ultimo].parola.fine
                if primaPausa < 0.3, dopoPausa < 0.3 {
                    unito[unito.count - 1].ultimo = tratti[k + 1].ultimo
                    k += 2
                    continue
                }
            }
            unito.append(t)
            k += 1
        }
        for t in unito { for i in t.primo...t.ultimo { persone[i] = t.persona } }
    }

    /// Il cambio di voce e' preciso a qualche decimo: se cade dentro una frase detta senza pause e la frase finisce o comincia
    /// entro tre parole, il cambio si sposta li'.
    private static func accostaAlleFrasi(_ voci: [Voce], _ persone: inout [Int]) {
        let massimo = 3, pausa = 0.5
        func attaccate(_ a: Int, _ b: Int) -> Bool { voci[b].parola.inizio - voci[a].parola.fine < pausa }
        var i = 1
        while i < persone.count {
            let prima = persone[i - 1], dopo = persone[i]
            guard prima != dopo, !voci[i - 1].chiudeFrase, attaccate(i - 1, i) else { i += 1; continue }

            // Indietro: le ultime parole di `prima` aprono la frase di `dopo`. Non toglie mai tutto il tratto.
            var indietro: Int?
            for n in 1...massimo {
                let j = i - n
                guard j >= 1, persone[j] == prima, persone[j - 1] == prima else { break }
                if voci[j - 1].chiudeFrase { indietro = n; break }
                guard attaccate(j - 1, j) else { break }
            }
            // Avanti: le prime parole di `dopo` chiudono la frase di `prima`.
            var avanti: Int?
            for n in 1...massimo {
                let k = i + n - 1
                guard k < persone.count, persone[k] == dopo, n == 1 || attaccate(k - 1, k) else { break }
                if voci[k].chiudeFrase { avanti = n; break }
            }

            if let a = avanti, a <= indietro ?? .max {
                for k in i..<(i + a) { persone[k] = prima }
                i += a
            } else if let n = indietro {
                for j in (i - n)..<i { persone[j] = dopo }
                i += 1
            } else {
                i += 1
            }
        }
    }

    /// Un pezzetto di frase di un'altra persona, attaccato senza pausa a una frase che continua, fa parte di quella frase.
    /// Pezzetto: fino a 6 parole e 2,5 s, senza fine frase al suo interno. Va a chi ha la frase prima se la continua
    /// (comincia in minuscolo, dopo una parola che non chiude la frase), a chi ha la frase dopo se questa lo continua.
    /// Se lo continuano tutte e due e sono persone diverse resta com'è. `soloInMezzo`: solo se prima e dopo c'è la stessa persona.
    private static func senzaFrammenti(_ voci: [Voce], _ persone: inout [Int], soloInMezzo: Bool) {
        let pausa = 0.5, parole = 6, durata = 2.5
        func minuscola(_ i: Int) -> Bool { voci[i].parola.testo.first(where: \.isLetter)?.isLowercase ?? false }
        for _ in 0..<3 {
            var cambiato = false
            var a = 0
            while a < persone.count {
                var b = a
                while b + 1 < persone.count, persone[b + 1] == persone[a] { b += 1 }
                defer { a = b + 1 }
                guard b - a + 1 <= parole, voci[b].parola.fine - voci[a].parola.inizio <= durata,
                      !(a..<b).contains(where: { voci[$0].chiudeFrase }) else { continue }
                let versoPrima = a > 0 && voci[a].parola.inizio - voci[a - 1].parola.fine < pausa
                    && !voci[a - 1].chiudeFrase && minuscola(a)
                let versoDopo = b + 1 < persone.count && voci[b + 1].parola.inizio - voci[b].parola.fine < pausa
                    && !voci[b].chiudeFrase && minuscola(b + 1)
                let nuova: Int?
                switch (versoPrima, versoDopo) {
                case (true, true): nuova = persone[a - 1] == persone[b + 1] ? persone[a - 1] : nil
                case (true, false): nuova = soloInMezzo ? nil : persone[a - 1]
                case (false, true): nuova = soloInMezzo ? nil : persone[b + 1]
                case (false, false): nuova = nil
                }
                if let nuova, nuova != persone[a] {
                    for i in a...b { persone[i] = nuova }
                    cambiato = true
                }
            }
            if !cambiato { break }
        }
    }

    /// Dopo le correzioni, chi ha parole per meno di 5 secondi e meno del 2% del parlato non è una persona in più:
    /// ogni suo tratto va alla persona più vicina nel tempo, prima o dopo. Resta se rimarrebbe una persona sola.
    private static func senzaPocheParole(_ voci: [Voce], _ persone: inout [Int]) {
        var totali: [Int: TimeInterval] = [:]
        for (v, p) in zip(voci, persone) { totali[p, default: 0] += max(0, v.parola.fine - v.parola.inizio) }
        let complessivo = totali.values.reduce(0, +)
        let poche = Set(totali.filter { $0.value < 5 && $0.value < complessivo * 0.02 }.keys)
        guard !poche.isEmpty, totali.count - poche.count >= 1 else { return }
        let originali = persone
        var a = 0
        while a < originali.count {
            var b = a
            while b + 1 < originali.count, originali[b + 1] == originali[a] { b += 1 }
            if poche.contains(originali[a]) {
                // Il vicino più prossimo che non è a sua volta da togliere.
                var prima: (Int, TimeInterval)?
                var j = a - 1
                while j >= 0, poche.contains(originali[j]) { j -= 1 }
                if j >= 0 { prima = (originali[j], voci[a].parola.inizio - voci[j].parola.fine) }
                var dopo: (Int, TimeInterval)?
                var k = b + 1
                while k < originali.count, poche.contains(originali[k]) { k += 1 }
                if k < originali.count { dopo = (originali[k], voci[k].parola.inizio - voci[b].parola.fine) }
                let scelta: Int? = switch (prima, dopo) {
                case let (p?, d?): p.1 <= d.1 ? p.0 : d.0
                case let (p?, nil): p.0
                case let (nil, d?): d.0
                case (nil, nil): nil
                }
                if let scelta { for i in a...b { persone[i] = scelta } }
            }
            a = b + 1
        }
    }

    // MARK: Sottofondo

    /// Toglie l'audio di sottofondo che il modello ha trascritto, per esempio una pubblicità in un'altra scheda.
    /// `livelli[i]` è il volume di `parole[i]`. Si toglie un tratto di parole di fila sotto il 10% del volume tipico
    /// (la mediana) se ha almeno 5 parole e almeno metà sono sotto il 5%. Le parole basse isolate restano.
    public static func senzaSottofondo(_ parole: [Parola], livelli: [Float]) -> [Parola] {
        guard parole.count == livelli.count, !parole.isEmpty else { return parole }
        let mediana = livelli.sorted()[livelli.count / 2]
        guard mediana > 0 else { return parole }
        let ordine = parole.indices.sorted { parole[$0].inizio != parole[$1].inizio ? parole[$0].inizio < parole[$1].inizio : $0 < $1 }
        var togli = Set<Int>()
        var tratto: [Int] = []
        func chiudi() {
            let bassissime = tratto.filter { livelli[$0] < mediana * 0.05 }.count
            if tratto.count >= 5, bassissime * 2 >= tratto.count { togli.formUnion(tratto) }
            tratto = []
        }
        for i in ordine {
            if livelli[i] < mediana * 0.1 { tratto.append(i) } else { chiudi() }
        }
        chiudi()
        guard !togli.isEmpty else { return parole }
        return parole.indices.filter { !togli.contains($0) }.map { parole[$0] }
    }

    // MARK: Battute da parole

    private typealias Gruppo = [(Parola, Parlante)]

    /// Parole consecutive della stessa persona con pausa sotto 2 s; oltre 60 s si chiude alla prima fine di frase.
    private static func gruppi(_ parole: Gruppo) -> [Gruppo] {
        var esito: [Gruppo] = []
        var corrente: Gruppo = []
        var fine: TimeInterval = 0
        for (parola, parlante) in parole {
            if let primo = corrente.first, primo.1 != parlante || parola.inizio - fine >= 2 {
                esito.append(corrente)
                corrente = []
            }
            fine = corrente.isEmpty ? parola.fine : max(fine, parola.fine)
            corrente.append((parola, parlante))
            if let primo = corrente.first, fine - primo.0.inizio > 60, chiudeFrase(parola) {
                esito.append(corrente)
                corrente = []
            }
        }
        if !corrente.isEmpty { esito.append(corrente) }
        return esito
    }

    private static func chiudeFrase(_ parola: Parola) -> Bool {
        parola.testo.last.map { ".?!".contains($0) } ?? false
    }

    private static func battuta(_ gruppo: Gruppo) -> Battuta {
        var b = Battuta(parlante: gruppo[0].1, inizio: gruppo[0].0.inizio, fine: gruppo[0].0.fine, testo: gruppo[0].0.testo)
        for (parola, _) in gruppo.dropFirst() {
            let conTesto = parola.testo.contains { $0.isLetter || $0.isNumber }
            b.testo += conTesto ? " " + parola.testo : parola.testo
            b.fine = max(b.fine, parola.fine)
        }
        // Un tempo per ogni pezzo del testo separato da uno spazio: la punteggiatura sta con la parola di prima.
        for (n, (parola, _)) in gruppo.enumerated() {
            let pezzi = parola.testo.split(separator: " ").count
            let nuovi = n == 0 || parola.testo.contains { $0.isLetter || $0.isNumber } ? pezzi : pezzi - 1
            b.tempi += [TimeInterval](repeating: parola.inizio, count: max(0, nuovi))
        }
        return b
    }

    /// Un intervento dell'altra traccia, di almeno 3 parole, detto mentre una battuta lunga continua,
    /// spezza la battuta: così si legge nell'ordine in cui è stato detto.
    /// I cenni di 1 o 2 parole («Sì.», «Certo.») non la spezzano.
    /// Ogni battuta esce con il momento da cui va messa in ordine: la ripresa dopo un intervento
    /// va dopo l'intervento anche quando la prima parola comincia un attimo prima.
    private static func spezza(_ gruppi: [Gruppo], dove interventi: [Battuta]) -> [(Battuta, TimeInterval)] {
        let veri = interventi
            .filter { $0.testo.split(separator: " ").filter { $0.contains { $0.isLetter || $0.isNumber } }.count >= 3 }
            .sorted { $0.inizio < $1.inizio }
        var esito: [(Battuta, TimeInterval)] = []
        for gruppo in gruppi {
            var da = 0
            var ordine = gruppo[0].0.inizio
            // Solo gli interventi che cominciano dentro la battuta.
            var k = primo(veri.count) { veri[$0].inizio > gruppo[0].0.inizio }
            let fineGruppo = gruppo.last!.0.inizio
            while k < veri.count, veri[k].inizio < fineGruppo {
                let intervento = veri[k]
                k += 1
                guard let i = taglio(gruppo, da: da, intervento) else { continue }
                esito.append((battuta(Array(gruppo[da...i])), ordine))
                da = i + 1
                ordine = max(gruppo[da].0.inizio, intervento.inizio + 0.001)
            }
            esito.append((battuta(Array(gruppo[da...])), ordine))
        }
        return esito
    }

    /// Il primo indice in `0..<n` per cui `vale` è vero; `vale` deve essere falso e poi sempre vero.
    private static func primo(_ n: Int, _ vale: (Int) -> Bool) -> Int {
        var basso = 0, alto = n
        while basso < alto {
            let mezzo = (basso + alto) / 2
            if vale(mezzo) { alto = mezzo } else { basso = mezzo + 1 }
        }
        return basso
    }

    /// Dove spezzare `gruppo[da...]` per far posto a `intervento`: dopo la parola all'indice restituito.
    /// Si preferisce la prima fine di frase dopo cui la battuta riprende al massimo 1,5 s prima
    /// dell'intervento (chi interrompe di solito risponde alla frase appena finita, e i tempi delle
    /// parole sono approssimati), ed entro 10 s dalla fine dell'intervento. Se non c'è, la pausa più
    /// lunga, con la ripresa non prima dell'intervento ed entro 2 s dalla sua fine.
    /// Nil se l'intervento non cade dentro la battuta o se la battuta finisce mentre l'altro parla.
    /// Le parole sono ordinate per inizio: si cerca solo intorno all'intervento.
    private static func taglio(_ gruppo: Gruppo, da: Int, _ intervento: Battuta) -> Int? {
        let ultimo = gruppo.count - 1
        guard ultimo - da >= 1, gruppo[da].0.inizio < intervento.inizio,
              gruppo[ultimo].0.inizio >= intervento.fine else { return nil }
        func riprende(_ i: Int) -> TimeInterval { gruppo[i + 1].0.inizio }
        let n = ultimo - da

        var i = da + primo(n) { riprende(da + $0) >= intervento.inizio - 1.5 }
        while i < ultimo, gruppo[i].0.inizio <= intervento.fine + 10 {
            if chiudeFrase(gruppo[i].0), gruppo[i].0.fine <= intervento.fine + 10 { return i }
            i += 1
        }

        var migliore: Int?
        i = da + primo(n) { riprende(da + $0) >= intervento.inizio }
        while i < ultimo, gruppo[i].0.inizio <= intervento.fine + 2 {
            let pausa = riprende(i) - gruppo[i].0.fine
            if gruppo[i].0.fine <= intervento.fine + 2,
               migliore.map({ pausa > riprende($0) - gruppo[$0].0.fine }) ?? true { migliore = i }
            i += 1
        }
        return migliore
    }

    // MARK: Markdown

    public static func markdown(_ riunione: Riunione, battute: [Battuta], dizionario: Dizionario, fuso: TimeZone = .current) -> String {
        let titolo = titolo(riunione)
        let minuti = max(1, Int((riunione.durata / 60).rounded()))
        let durata = minuti == 1 ? "1 minuto" : "\(minuti) minuti"
        let parlanti = Set(battute.map(\.parlante)).count

        var testo = "# \(titolo)\n\n"
        testo += "Inizio: \(formatta(riunione.inizio, "yyyy-MM-dd HH:mm", fuso)). Durata: \(durata). Parlanti: \(parlanti).\n"
        // Il codice non cambia mai: chi legge il file riconosce la riunione anche dopo un nome nuovo.
        testo += "Riunione: \(riunione.codice)\n\n"
        if riunione.stato == .interrotta {
            testo += "Registrazione interrotta: la parte finale può mancare.\n\n"
        }
        // Le battute restano nel loro ordine (chi interviene puo' venire prima di una ripresa cominciata un attimo dopo):
        // segni e pause si infilano prima della prima battuta che comincia dopo di loro.
        var extra: [(tempo: TimeInterval, testo: String)] = (riunione.pause ?? []).map {
            ($0.inizio, "[\(orologio($0.inizio))] — Pausa fino a \(orologio($0.fine)) —")
        }
        extra += (riunione.segni ?? []).map { ($0, "[\(orologio($0))] — Segno —") }
        extra.sort { $0.tempo < $1.tempo }
        var righe: [String] = []
        var prossimo = 0
        for b in battute {
            while prossimo < extra.count, extra[prossimo].tempo <= b.inizio {
                righe.append(extra[prossimo].testo)
                prossimo += 1
            }
            righe.append("[\(orologio(b.inizio))] **\(etichetta(b.parlante, riunione.persone)):** \(dizionario.applica(a: b.testo))")
        }
        righe += extra[prossimo...].map(\.testo)
        if battute.isEmpty {
            testo += "Nessuna parola riconosciuta.\n"
            if !righe.isEmpty { testo += "\n" }
        }
        if !righe.isEmpty {
            testo += righe.joined(separator: "\n") + "\n"
        }
        return testo
    }

    /// La prima riga del testo, senza il cancelletto: il nome se c'e', altrimenti «Riunione su Zoom».
    static func titolo(_ riunione: Riunione) -> String {
        if let nome = riunione.nome { return senzaControlli(nome) }
        return riunione.app.map { "Riunione su " + senzaControlli($0) } ?? "Riunione"
    }

    /// Lo stesso testo con il titolo di `riunione` nella prima riga. Se la prima riga non e' un titolo non cambia niente:
    /// qualcuno l'ha riscritta a mano.
    public static func conTitolo(_ markdown: String, _ riunione: Riunione) -> String {
        guard markdown.hasPrefix("# ") else { return markdown }
        let resto = markdown.firstIndex(of: "\n").map { markdown[$0...] } ?? ""
        return "# \(titolo(riunione))" + resto
    }

    private static func etichetta(_ parlante: Parlante, _ persone: [String: String]?) -> String {
        switch parlante {
        case .tu: "Tu"
        case .persona(let n): etichetta(String(n), persone)
        case .altri: "Altri"
        }
    }

    private static func etichetta(_ numero: String, _ persone: [String: String]?) -> String {
        persone?[numero].map(senzaControlli) ?? "Persona \(numero)"
    }

    /// Lo stesso testo con le etichette delle persone passate dai nomi `vecchie` ai nomi `nuove`.
    /// Tocca solo l'etichetta in testa a una battuta (`[mm:ss] **Persona 1:**`); il resto della riga resta com'e'.
    public static func conPersone(_ markdown: String, da vecchie: [String: String]?, a nuove: [String: String]?) -> String {
        var cambi: [String: String] = [:]
        for numero in Set((vecchie ?? [:]).keys).union((nuove ?? [:]).keys) {
            let prima = etichetta(numero, vecchie), dopo = etichetta(numero, nuove)
            if prima != dopo { cambi[prima] = dopo }
        }
        guard !cambi.isEmpty else { return markdown }
        let righe = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { riga -> Substring in
            guard riga.hasPrefix("["), let apre = riga.range(of: "] **"),
                  let chiude = riga.range(of: ":** ", range: apre.upperBound..<riga.endIndex) ?? riga.range(of: ":**", range: apre.upperBound..<riga.endIndex),
                  let nuova = cambi[String(riga[apre.upperBound..<chiude.lowerBound])] else { return riga }
            return riga[..<apre.upperBound] + nuova + riga[chiude.lowerBound...]
        }
        return righe.joined(separator: "\n")
    }

    /// `mm:ss`, con i minuti che superano 59.
    private static func orologio(_ secondi: TimeInterval) -> String {
        let totale = max(0, Int(secondi.rounded(.down)))
        return String(format: "%02d:%02d", totale / 60, totale % 60)
    }

    private static func formatta(_ data: Date, _ formato: String, _ fuso: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = fuso
        f.dateFormat = formato
        return f.string(from: data)
    }

    private static func senzaControlli(_ testo: String) -> String {
        String(String.UnicodeScalarView(testo.unicodeScalars.filter { $0.properties.generalCategory != .control }))
    }

    // MARK: Nome del file

    /// Senza estensione: `2026-12-16 15.04 Zoom`, o con il nome della riunione al posto dell'app.
    public static func nomeFile(_ riunione: Riunione, fuso: TimeZone = .current) -> String {
        var app = senzaControlli(riunione.nome ?? riunione.app ?? "")
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: ":", with: "")
        app = String(app.prefix(60)).trimmingCharacters(in: .whitespaces)
        if app.isEmpty { app = "Riunione" }
        return "\(formatta(riunione.inizio, "yyyy-MM-dd HH.mm", fuso)) \(app)"
    }
}

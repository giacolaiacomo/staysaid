import Foundation

/// From words and turns to transcript lines, and from lines to the Markdown file.
public enum ComponiRiunione {
    /// A word already cleaned, with its normalized form for comparisons.
    private struct Voce {
        var parola: Parola
        var norma: String
        /// Normalized parts: «non-disclosure» counts as «non» and «disclosure».
        var parti: [String]
        var chiudeFrase: Bool { parola.testo.last.map { ".?!".contains($0) } ?? false }
    }

    // MARK: Lines

    /// `turni` nil: speaker separation not available, the others become `.altri`.
    public static func battute(tu: [Parola], altri: [Parola], turni: [Turno]?) -> [Battuta] {
        let vociAltri = prepara(altri)
        let vociTu = senzaEco(prepara(tu), altri: vociAltri)
        let parlantiAltri = assegnaParlanti(vociAltri, turni: turni)

        let gruppiTu = gruppi(vociTu.map { ($0.parola, Parlante.tu) })
        let gruppiAltri = gruppi(zip(vociAltri, parlantiAltri).map { ($0.parola, $1) })
        let delTu = spezza(gruppiTu, dove: gruppiAltri.map(battuta))
        let degliAltri = spezza(gruppiAltri, dove: gruppiTu.map(battuta))

        // Order by start (or by resumption after an interjection); on ties the others come first.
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

    /// Removes empty words and sorts by start.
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

    // MARK: Echo

    /// Removes from the microphone the groups that repeat what the others say.
    private static func senzaEco(_ tu: [Voce], altri: [Voce]) -> [Voce] {
        guard !tu.isEmpty, !altri.isEmpty else { return tu }
        let inizi = altri.map(\.parola.inizio)

        // Is there an identical word from `altri` starting within `margine` seconds?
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
                // Inside a real group there can be a bit of echo attached without a pause: 4 or more words in a row
                // equal to the others' within 1.2 s are removed.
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

    // MARK: Speakers

    private static func assegnaParlanti(_ voci: [Voce], turni: [Turno]?) -> [Parlante] {
        guard let turni, !turni.isEmpty, !voci.isEmpty else { return Array(repeating: .altri, count: voci.count) }
        let validi = senzaFantasmi(turni).sorted { $0.inizio < $1.inizio }
        let trovate = persone(voci, turni: validi)
        guard trovate.contains(where: { $0 != nil }) else { return Array(repeating: .altri, count: voci.count) }

        // No turn: the speaker of the previous word, otherwise of the next one.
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
        // First the fragments in the middle of a single person's sentence: left there they would move the speaker change
        // the wrong way. After the shift, all of them.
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

    /// Whoever speaks less than 5 seconds and less than 2% of the speech is removed, unless one person or none would remain.
    private static func senzaFantasmi(_ turni: [Turno]) -> [Turno] {
        var totali: [Int: TimeInterval] = [:]
        for t in turni { totali[t.persona, default: 0] += max(0, t.fine - t.inizio) }
        let complessivo = totali.values.reduce(0, +)
        let fantasmi = Set(totali.filter { $0.value < 5 && $0.value < complessivo * 0.02 }.keys)
        guard !fantasmi.isEmpty, totali.count - fantasmi.count > 1 else { return turni }
        return turni.filter { !fantasmi.contains($0.persona) }
    }

    /// For each word, the speaker of the turn containing its midpoint (tolerance 0.3 s).
    private static func persone(_ voci: [Voce], turni: [Turno]) -> [Int?] {
        let tolleranza = 0.3
        var massimoFine: [TimeInterval] = []
        var corrente = -Double.infinity
        for t in turni { corrente = max(corrente, t.fine); massimoFine.append(corrente) }

        return voci.map { voce in
            let medio = (voce.parola.inizio + voce.parola.fine) / 2
            // First turn that starts too late to contain the midpoint.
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
                    // First the turn that actually contains the word, then the nearest center: otherwise at the boundary
                    // a short turn would steal words from a long one.
                    let f = max(0, t.inizio - medio, medio - t.fine)
                    let d = abs(medio - (t.inizio + t.fine) / 2)
                    if f < fuori || (f == fuori && d <= distanza) { fuori = f; distanza = d; migliore = t.persona }
                }
                j -= 1
            }
            return migliore
        }
    }

    /// One or two words of B between words of A, with less than 0.3 s of pause on both sides, go back to A.
    private static func senzaSfarfallio(_ voci: [Voce], _ persone: inout [Int]) {
        guard persone.count >= 3 else { return }
        // Consecutive runs of the same speaker: (person, first, last).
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

    /// The speaker change is accurate to a few tenths: if it falls inside a sentence said without pauses and the sentence
    /// ends or starts within three words, the change moves there.
    private static func accostaAlleFrasi(_ voci: [Voce], _ persone: inout [Int]) {
        let massimo = 3, pausa = 0.5
        func attaccate(_ a: Int, _ b: Int) -> Bool { voci[b].parola.inizio - voci[a].parola.fine < pausa }
        var i = 1
        while i < persone.count {
            let prima = persone[i - 1], dopo = persone[i]
            guard prima != dopo, !voci[i - 1].chiudeFrase, attaccate(i - 1, i) else { i += 1; continue }

            // Backward: the last words of `prima` open the sentence of `dopo`. Never removes the whole stretch.
            var indietro: Int?
            for n in 1...massimo {
                let j = i - n
                guard j >= 1, persone[j] == prima, persone[j - 1] == prima else { break }
                if voci[j - 1].chiudeFrase { indietro = n; break }
                guard attaccate(j - 1, j) else { break }
            }
            // Forward: the first words of `dopo` close the sentence of `prima`.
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

    /// A sentence fragment from another person, attached without a pause to a sentence that goes on, is part of that sentence.
    /// Fragment: up to 6 words and 2.5 s, with no sentence end inside. It goes to whoever has the sentence before if it continues it
    /// (starts in lowercase, after a word that does not close the sentence), to whoever has the sentence after if that continues it.
    /// If both continue it and they are different people it stays as is. `soloInMezzo`: only if the same person is before and after.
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

    /// After the corrections, whoever has words for less than 5 seconds and less than 2% of the speech is not an extra person:
    /// each of their stretches goes to the person nearest in time, before or after. Stays if only one person would remain.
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
                // The nearest neighbor that is not itself being removed.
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

    // MARK: Background

    /// Removes background audio the model transcribed, for example an ad in another tab.
    /// `livelli[i]` is the volume of `parole[i]`. A run of consecutive words below 10% of the typical volume
    /// (the median) is removed if it has at least 5 words and at least half are below 5%. Isolated quiet words stay.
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

    // MARK: Lines from words

    private typealias Gruppo = [(Parola, Parlante)]

    /// Consecutive words of the same speaker with a pause under 2 s; past 60 s it closes at the first sentence end.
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
        // One time for each space separated piece of text: punctuation goes with the preceding word.
        for (n, (parola, _)) in gruppo.enumerated() {
            let pezzi = parola.testo.split(separator: " ").count
            let nuovi = n == 0 || parola.testo.contains { $0.isLetter || $0.isNumber } ? pezzi : pezzi - 1
            b.tempi += [TimeInterval](repeating: parola.inizio, count: max(0, nuovi))
        }
        return b
    }

    /// An interjection from the other track, at least 3 words long, said while a long line goes on,
    /// splits the line: that way it reads in the order it was said.
    /// Nods of 1 or 2 words («Yes.», «Sure.») do not split it.
    /// Each line comes out with the moment to sort it by: the resumption after an interjection
    /// goes after the interjection even when its first word starts a moment earlier.
    private static func spezza(_ gruppi: [Gruppo], dove interventi: [Battuta]) -> [(Battuta, TimeInterval)] {
        let veri = interventi
            .filter { $0.testo.split(separator: " ").filter { $0.contains { $0.isLetter || $0.isNumber } }.count >= 3 }
            .sorted { $0.inizio < $1.inizio }
        var esito: [(Battuta, TimeInterval)] = []
        for gruppo in gruppi {
            var da = 0
            var ordine = gruppo[0].0.inizio
            // Only interjections that start inside the line.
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

    /// The first index in `0..<n` for which `vale` is true; `vale` must be false and then always true.
    private static func primo(_ n: Int, _ vale: (Int) -> Bool) -> Int {
        var basso = 0, alto = n
        while basso < alto {
            let mezzo = (basso + alto) / 2
            if vale(mezzo) { alto = mezzo } else { basso = mezzo + 1 }
        }
        return basso
    }

    /// Where to split `gruppo[da...]` to make room for `intervento`: after the word at the returned index.
    /// Preferred is the first sentence end after which the line resumes at most 1.5 s before
    /// the interjection (whoever interrupts usually answers the sentence just finished, and word
    /// times are approximate), and within 10 s of the end of the interjection. Failing that, the longest
    /// pause, resuming no earlier than the interjection and within 2 s of its end.
    /// Nil if the interjection does not fall inside the line or if the line ends while the other is speaking.
    /// Words are sorted by start: only the area around the interjection is searched.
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
        // The code never changes: whoever reads the file recognizes the meeting even after a new name.
        testo += "Riunione: \(riunione.codice)\n\n"
        if riunione.stato == .interrotta {
            testo += "Registrazione interrotta: la parte finale può mancare.\n\n"
        }
        // Lines keep their order (an interjection can come before a resumption that started a moment later):
        // marks and pauses slot in before the first line that starts after them.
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

    /// The first line of the text, without the hash: the name if there is one, otherwise «Riunione su Zoom».
    static func titolo(_ riunione: Riunione) -> String {
        if let nome = riunione.nome { return senzaControlli(nome) }
        return riunione.app.map { "Riunione su " + senzaControlli($0) } ?? "Riunione"
    }

    /// The same text with the title of `riunione` on the first line. If the first line is not a title nothing changes:
    /// someone rewrote it by hand.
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

    /// The same text with speaker labels switched from the `vecchie` names to the `nuove` names.
    /// Only touches the label at the head of a line (`[mm:ss] **Persona 1:**`); the rest of the line stays as is.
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

    /// `mm:ss`, with minutes going past 59.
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

    // MARK: File name

    /// No extension: `2026-12-16 15.04 Zoom`, or with the meeting name instead of the app.
    public static func nomeFile(_ riunione: Riunione, fuso: TimeZone = .current) -> String {
        var app = senzaControlli(riunione.nome ?? riunione.app ?? "")
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: ":", with: "")
        app = String(app.prefix(60)).trimmingCharacters(in: .whitespaces)
        if app.isEmpty { app = "Riunione" }
        return "\(formatta(riunione.inizio, "yyyy-MM-dd HH.mm", fuso)) \(app)"
    }
}

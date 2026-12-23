import Foundation

/// Subtitles of a meeting in SRT, built from the text the person sees and the saved word times.
public enum Sottotitoli {
    private static let caratteriMassimi = 84
    private static let caratteriPrimaRiga = 42
    private static let durataMassima: TimeInterval = 7
    private static let durataMinima: TimeInterval = 0.5
    private static let durataSenzaFine: TimeInterval = 5

    private struct Parlata {
        let parole: [String]
        /// One start for each word.
        let inizi: [TimeInterval]
        let fine: TimeInterval
    }

    private struct Blocco {
        let inizio: TimeInterval
        let fine: TimeInterval
        let testo: String
    }

    /// `tempi` is the content of `battute.json`, one entry per spoken line in text order; it can be empty
    /// or of a different count (older meetings), and then the times fall back to the ones written in the text.
    /// `nome` turns the name stored in the file («Tu», «Persona 2», a given name) into the one to show.
    public static func srt(testo: TestoRiunione, tempi: [TempiBattuta], nome: (String) -> String) -> String {
        let righe = testo.righe.filter { $0.chi != nil }
        let conTempi = tempi.count == righe.count
        var blocchi: [Blocco] = []
        for (n, riga) in righe.enumerated() {
            let parole = riga.testo.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let chi = riga.chi, !parole.isEmpty else { continue }
            let parlata: Parlata
            if conTempi {
                parlata = misurata(parole, tempi[n])
            } else {
                let dopo = n + 1 < righe.count ? righe[n + 1].tempo : riga.tempo
                let fine = dopo > riga.tempo ? dopo : riga.tempo + durataSenzaFine
                parlata = Parlata(parole: parole, inizi: distribuiti(parole.count, da: riga.tempo, a: fine), fine: fine)
            }
            blocchi += spezza(parlata, etichetta: "\(nome(chi)): ")
        }
        // Lines are not always in time order; on a tie the text order stays.
        let ordinati = blocchi.enumerated().sorted { ($0.element.inizio, $0.offset) < ($1.element.inizio, $1.offset) }
        return ordinati.enumerated().map { numero, voce in
            "\(numero + 1)\n\(orario(voce.element.inizio)) --> \(orario(voce.element.fine))\n\(voce.element.testo)\n\n"
        }.joined()
    }

    /// The saved times; the dictionary may have changed the number of words, so they are picked in proportion.
    private static func misurata(_ parole: [String], _ t: TempiBattuta) -> Parlata {
        let inizi = t.tempi.isEmpty
            ? distribuiti(parole.count, da: t.inizio, a: t.fine)
            : parole.indices.map { t.tempi[min(t.tempi.count - 1, $0 * t.tempi.count / parole.count)] }
        return Parlata(parole: parole, inizi: inizi, fine: t.fine)
    }

    private static func distribuiti(_ quante: Int, da inizio: TimeInterval, a fine: TimeInterval) -> [TimeInterval] {
        (0..<quante).map { inizio + (fine - inizio) * Double($0) / Double(quante) }
    }

    /// As few subtitles as the limits allow, and of similar length: filling each one to the brim
    /// would leave a last one of a word or two that flashes by.
    private static func spezza(_ parlata: Parlata, etichetta: String) -> [Blocco] {
        let pieni = spezza(parlata, etichetta: etichetta, caratteri: caratteriMassimi)
        guard pieni.count > 1 else { return pieni }
        let totale = etichetta.count + parlata.parole.reduce(0) { $0 + $1.count + 1 }
        var limite = totale / pieni.count
        while limite < caratteriMassimi {
            let pari = spezza(parlata, etichetta: etichetta, caratteri: limite)
            if pari.count <= pieni.count { return pari }
            limite += 4
        }
        return pieni
    }

    private static func spezza(_ parlata: Parlata, etichetta: String, caratteri: Int) -> [Blocco] {
        let parole = parlata.parole, inizi = parlata.inizi
        var blocchi: [Blocco] = []
        var primo = 0
        while primo < parole.count {
            var testo = (primo == 0 ? etichetta : "") + parole[primo]
            var dopo = primo + 1
            while dopo < parole.count {
                // The word to add lasts until the following one starts.
                let finisce = dopo + 1 < parole.count ? inizi[dopo + 1] : parlata.fine
                guard testo.count + 1 + parole[dopo].count <= caratteri,
                      finisce - inizi[primo] <= durataMassima + 0.001 else { break }
                testo += " " + parole[dopo]
                dopo += 1
            }
            var fine = dopo < parole.count ? inizi[dopo] : parlata.fine
            if fine - inizi[primo] < durataMinima { fine = inizi[primo] + durataMinima }
            blocchi.append(Blocco(inizio: inizi[primo], fine: fine, testo: suDueRighe(testo)))
            primo = dopo
        }
        return blocchi
    }

    private static func suDueRighe(_ testo: String) -> String {
        let parole = testo.split(whereSeparator: \.isWhitespace).map(String.init)
        var prima = parole.first ?? ""
        var usate = 1
        while usate < parole.count, prima.count + 1 + parole[usate].count <= caratteriPrimaRiga {
            prima += " " + parole[usate]
            usate += 1
        }
        let resto = parole.dropFirst(usate).joined(separator: " ")
        return resto.isEmpty ? prima : prima + "\n" + resto
    }

    /// `HH:MM:SS,mmm`.
    private static func orario(_ secondi: TimeInterval) -> String {
        let millesimi = Int((max(0, secondi) * 1000).rounded())
        return String(format: "%02ld:%02ld:%02ld,%03ld",
                      millesimi / 3_600_000, millesimi / 60_000 % 60, millesimi / 1000 % 60, millesimi % 1000)
    }
}

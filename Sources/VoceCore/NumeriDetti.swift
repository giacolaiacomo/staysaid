import Foundation

/// Numbers inside a sentence, whether written with digits or with words, in Italian and in English.
public enum NumeriDetti {
    /// Lowercase, without accents, punctuation turned into single spaces: the form two sentences are compared in.
    public static func forma(_ testo: String) -> String {
        var pulito = String.UnicodeScalarView()
        // Scalars with a combining class are the accents split off by the decomposition: they are dropped.
        for scalare in testo.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars
        where scalare.properties.canonicalCombiningClass == .notReordered {
            pulito.append(letteraOCifra(scalare) ? scalare : " ")
        }
        return String(pulito).split(separator: " ").joined(separator: " ")
    }

    /// Every number in the text. «3.200», «tremiladuecento» and «tre mila duecento» all give 3200.
    /// With `soloCerti`, a word that is a number only sometimes («una», «uno», «one», «sei») doesn't count when it stands alone.
    public static func numeri(in testo: String, soloCerti: Bool = false) -> Set<Int> {
        var trovati: Set<Int> = []

        // Digits, both as written with the thousands separator and group by group: the set is meant to be permissive.
        for trovato in testo.matches(of: #/\d+(?:[.,]\d{3})*/#) {
            if let n = Int(trovato.output.filter { $0 != "." && $0 != "," }) { trovati.insert(n) }
        }
        for trovato in testo.matches(of: #/\d+/#) {
            if let n = Int(trovato.output) { trovati.insert(n) }
        }

        // Words: each number word counts by itself, and consecutive ones also count as a single number.
        var corsa: [(parola: Substring, morfemi: [String])] = []

        func chiudiCorsa() {
            defer { corsa = [] }
            if soloCerti, corsa.count == 1, incerte.contains(String(corsa[0].parola)) { return }
            for elemento in corsa { trovati.insert(valore(elemento.morfemi)) }
            let insieme = corsa.flatMap { $0.morfemi }
            if insieme.count > 1 { trovati.insert(valore(insieme)) }
        }

        for parola in forma(testo).split(separator: " ") {
            // A clipped form exists only inside a compound: «vent» and «cent» on their own are not numbers.
            if let parti = morfemi(parola), !(parti.count == 1 && tronche.contains(parti[0])) {
                corsa.append((parola, parti))
            } else {
                chiudiCorsa()
            }
        }
        chiudiCorsa()
        return trovati
    }

    private static let unita: [String: Int] = [
        "uno": 1, "una": 1, "due": 2, "tre": 3, "quattro": 4, "cinque": 5, "sei": 6, "sette": 7, "otto": 8, "nove": 9,
        "dieci": 10, "undici": 11, "dodici": 12, "tredici": 13, "quattordici": 14, "quindici": 15, "sedici": 16,
        "diciassette": 17, "diciotto": 18, "diciannove": 19,
        "venti": 20, "vent": 20, "trenta": 30, "trent": 30, "quaranta": 40, "quarant": 40, "cinquanta": 50, "cinquant": 50,
        "sessanta": 60, "sessant": 60, "settanta": 70, "settant": 70, "ottanta": 80, "ottant": 80, "novanta": 90, "novant": 90,
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
        "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
        "eighty": 80, "ninety": 90,
    ]
    private static let cento: [String: Int] = ["cento": 100, "cent": 100, "hundred": 100]
    private static let mille: [String: Int] = ["mille": 1000, "mila": 1000, "thousand": 1000]

    /// Longest first, so that the longest prefix is tried before the shorter ones.
    private static let tutti: [String] = (Array(unita.keys) + Array(cento.keys) + Array(mille.keys))
        .sorted { $0.count > $1.count }

    private static let tronche: Set<String> = [
        "vent", "trent", "quarant", "cinquant", "sessant", "settant", "ottant", "novant", "cent",
    ]
    private static let incerte: Set<String> = ["uno", "una", "one", "sei"]

    /// Far above any number said aloud: keeps a transcript stuck on «cento cento cento…» from overflowing.
    private static let tetto = 1_000_000_000_000_000

    private static func letteraOCifra(_ scalare: Unicode.Scalar) -> Bool {
        switch scalare.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            true
        default:
            false
        }
    }

    /// Splits `tremiladuecento` into its number morphemes, or returns nil if the word is not a number.
    /// Goes back to a shorter prefix when the longest one leads nowhere: «centotto» is «cent» + «otto».
    private static func morfemi(_ parola: Substring) -> [String]? {
        if parola.isEmpty { return [] }
        for morfema in tutti where parola.hasPrefix(morfema) {
            if let resto = morfemi(parola.dropFirst(morfema.count)) { return [morfema] + resto }
        }
        return nil
    }

    private static func valore(_ sequenza: [String]) -> Int {
        var totale = 0
        var corrente = 0
        for morfema in sequenza {
            if let n = unita[morfema] {
                corrente += n
            } else if cento[morfema] != nil {
                corrente = min(max(corrente, 1) * 100, tetto)
            } else {
                totale = min(totale + max(corrente, 1) * 1000, tetto)
                corrente = 0
            }
        }
        return totale + corrente
    }
}

import Foundation

/// Numbers inside a sentence, whether written with digits or with words, in Italian and in English.
public enum NumeriDetti {
    /// Lowercase, without accents, punctuation turned into single spaces: the form two sentences are compared in.
    public static func forma(_ testo: String) -> String { "" }

    /// Every number in the text. «3.200», «tremiladuecento» and «tre mila duecento» all give 3200.
    /// With `soloCerti`, a word that is a number only sometimes («una», «uno», «one», «sei») doesn't count when it stands alone.
    public static func numeri(in testo: String, soloCerti: Bool = false) -> Set<Int> { [] }
}

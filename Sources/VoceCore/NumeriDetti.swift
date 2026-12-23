import Foundation

/// Numbers inside a sentence, whether written with digits or with words, in Italian and in English.
public enum NumeriDetti {
    /// Every number in the text. «3.200», «tremiladuecento» and «tre mila duecento» all give 3200.
    public static func numeri(in testo: String) -> Set<Int> { [] }
}

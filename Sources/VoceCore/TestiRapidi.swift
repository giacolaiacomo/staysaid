import Foundation

/// A quick text: say the key phrase alone and the long text is written in its place.
public struct TestoRapido: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// What the person says.
    public var frase: String
    /// What gets written; can span several lines.
    public var testo: String

    public init(id: UUID = UUID(), frase: String, testo: String) {
        self.id = id
        self.frase = frase
        self.testo = testo
    }
}

public enum TestiRapidi {
    public static let nomeFile = "testi-rapidi.json"

    /// The text to write when the whole dictation is one key phrase; nil otherwise.
    /// Case, punctuation and extra spaces don't count; a key phrase inside a longer sentence never expands.
    public static func espandi(_ dettatura: String, con testi: [TestoRapido]) -> String? {
        let detta = forma(dettatura)
        guard !detta.isEmpty,
              let rapido = testi.first(where: { forma($0.frase) == detta }),
              !rapido.testo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return rapido.testo
    }

    /// Comparison form: lowercase words of letters and digits, single-spaced. Accents count.
    private static func forma(_ testo: String) -> String {
        testo.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .joined(separator: " ")
    }
}

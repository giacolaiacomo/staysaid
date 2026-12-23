import Foundation

/// A dictionary word as the app user sees it: the correct form and every way it gets heard.
/// On disk they remain the pair entries of `Dizionario`.
public struct ParolaDizionario: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var scritto: String
    public var sentiti: [String]
    public init(id: UUID = UUID(), scritto: String, sentiti: [String]) { self.id = id; self.scritto = scritto; self.sentiti = sentiti }
}

extension Array where Element == ParolaDizionario {
    /// Entries with the same correct form are grouped, in order of appearance.
    public init(_ dizionario: Dizionario) {
        self = []
        for voce in dizionario.voci {
            if let n = firstIndex(where: { $0.scritto == voce.scritto }) { self[n].sentiti.append(voce.sentito) }
            else { append(ParolaDizionario(scritto: voce.scritto, sentiti: [voce.sentito])) }
        }
    }

    /// In alphabetical order, ignoring case and accents. Searches the correct form and the mishearings.
    public func inOrdine(cercando testo: String = "") -> [ParolaDizionario] {
        filter { p in testo.isEmpty || ([p.scritto] + p.sentiti).contains { $0.localizedStandardContains(testo) } }
            .sorted { $0.scritto.localizedStandardCompare($1.scritto) == .orderedAscending }
    }

    public var dizionario: Dizionario {
        Dizionario(voci: flatMap { p in p.sentiti.map { VoceDizionario(sentito: $0, scritto: p.scritto) } })
    }

    /// Adds a way of hearing to a word, creating it if missing. One already present elsewhere moves here.
    /// False if either part is missing.
    @discardableResult
    public mutating func aggiungi(sentito: String, scritto: String) -> Bool {
        let sentito = sentito.trimmingCharacters(in: .whitespacesAndNewlines)
        let scritto = scritto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentito.isEmpty, !scritto.isEmpty else { return false }
        for n in indices { self[n].sentiti.removeAll { $0.compare(sentito, options: .caseInsensitive) == .orderedSame } }
        if let n = firstIndex(where: { $0.scritto == scritto }) { self[n].sentiti.append(sentito) }
        else { insert(ParolaDizionario(scritto: scritto, sentiti: [sentito]), at: 0) }
        removeAll { $0.sentiti.isEmpty }
        return true
    }
}

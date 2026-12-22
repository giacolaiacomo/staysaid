import Foundation

/// Una parola del dizionario come la vede chi usa l'app: la forma giusta e tutti i modi in cui viene sentita.
/// Sul disco restano le voci a coppie di `Dizionario`.
public struct ParolaDizionario: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var scritto: String
    public var sentiti: [String]
    public init(id: UUID = UUID(), scritto: String, sentiti: [String]) { self.id = id; self.scritto = scritto; self.sentiti = sentiti }

    /// Quante volte la forma giusta compare, a parole intere e con le stesse maiuscole.
    public func conta(in testi: [String]) -> Int {
        guard !scritto.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: scritto) + #"(?![\p{L}\p{N}_])"#)
        else { return 0 }
        return testi.reduce(0) { $0 + regex.numberOfMatches(in: $1, range: NSRange(location: 0, length: ($1 as NSString).length)) }
    }
}

extension Array where Element == ParolaDizionario {
    /// Le voci con la stessa forma giusta stanno insieme, nell'ordine in cui compaiono.
    public init(_ dizionario: Dizionario) {
        self = []
        for voce in dizionario.voci {
            if let n = firstIndex(where: { $0.scritto == voce.scritto }) { self[n].sentiti.append(voce.sentito) }
            else { append(ParolaDizionario(scritto: voce.scritto, sentiti: [voce.sentito])) }
        }
    }

    public var dizionario: Dizionario {
        Dizionario(voci: flatMap { p in p.sentiti.map { VoceDizionario(sentito: $0, scritto: p.scritto) } })
    }

    /// Aggiunge un modo di sentire a una parola, che nasce se non c'e'. Un modo gia' presente altrove si sposta qui.
    /// Falso se manca una delle due parti.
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

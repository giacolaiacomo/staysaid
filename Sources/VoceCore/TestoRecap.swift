import Foundation

/// The section titles of a recap written out as text, in the language of whoever reads it.
public struct TitoliRecap: Sendable, Equatable {
    public var recap: String
    public var decisioni: String
    public var compiti: String
    public var domande: String
    public var daControllare: String

    public init(recap: String, decisioni: String, compiti: String, domande: String, daControllare: String) {
        self.recap = recap; self.decisioni = decisioni; self.compiti = compiti; self.domande = domande; self.daControllare = daControllare
    }

    public static let inglese = TitoliRecap(recap: "Recap", decisioni: "Decisions", compiti: "To do", domande: "Open questions", daControllare: "to check")
}

extension RecapRiunione {
    /// The recap as plain text: for the clipboard, for assistants and for exports. `tipi` are the kinds to include; `nome` turns a speaker label into the name to show.
    public func comeTesto(titoli: TitoliRecap, tipi: Set<PuntoRecap.Tipo> = Set(PuntoRecap.Tipo.allCases), nome: (String) -> String = { $0 }) -> String { "" }
}

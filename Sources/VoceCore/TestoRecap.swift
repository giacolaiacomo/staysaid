import Foundation

/// The section titles of a recap written out as text, in the language of whoever reads it.
public struct TitoliRecap: Sendable, Equatable {
    public var recap: String
    public var decisioni: String
    public var compiti: String
    public var domande: String
    public var punti: String
    public var daControllare: String

    public init(recap: String, decisioni: String, compiti: String, domande: String, punti: String, daControllare: String) {
        self.recap = recap; self.decisioni = decisioni; self.compiti = compiti; self.domande = domande; self.punti = punti
        self.daControllare = daControllare
    }

    public static let inglese = TitoliRecap(recap: "Recap", decisioni: "Decisions", compiti: "To do", domande: "Open questions", punti: "Key points",
                                            daControllare: "to check")
}

extension RecapRiunione {
    /// The recap as plain text: for the clipboard, for assistants and for exports. `tipi` are the kinds to include; `nome` turns a speaker label into the name to show.
    public func comeTesto(titoli: TitoliRecap, tipi: Set<PuntoRecap.Tipo> = Set(PuntoRecap.Tipo.allCases), nome: (String) -> String = { $0 }) -> String {
        var blocchi = [titoli.recap]
        if let riassunto = riassunto?.trimmingCharacters(in: .whitespacesAndNewlines), !riassunto.isEmpty { blocchi.append(riassunto) }
        let sezioni: [(tipo: PuntoRecap.Tipo, titolo: String)] = [
            (.punto, titoli.punti), (.decisione, titoli.decisioni), (.compito, titoli.compiti), (.domanda, titoli.domande),
        ]
        for sezione in sezioni where tipi.contains(sezione.tipo) {
            let suoi = punti.filter { $0.tipo == sezione.tipo }.sorted { $0.secondi < $1.secondi }
            guard !suoi.isEmpty else { continue }
            let righe = suoi.map { punto -> String in
                var riga = "- \(Self.minuto(punto.secondi)) "
                if punto.tipo == .compito, let chi = punto.chi, !chi.isEmpty { riga += nome(chi) + ": " }
                riga += punto.testo
                if punto.daControllare == true { riga += " (\(titoli.daControllare))" }
                return riga
            }
            blocchi.append(([sezione.titolo] + righe).joined(separator: "\n"))
        }
        return blocchi.joined(separator: "\n\n")
    }

    /// `[mm:ss]`, or `[h:mm:ss]` from one hour up. The cap keeps a damaged file from overflowing the conversion.
    private static func minuto(_ secondi: TimeInterval) -> String {
        let s = Int(min(max(0, secondi), 1_000_000_000))
        return s < 3600 ? String(format: "[%02d:%02d]", s / 60, s % 60) : String(format: "[%d:%02d:%02d]", s / 3600, s / 60 % 60, s % 60)
    }
}

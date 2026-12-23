import Foundation

/// A command that arrives from outside as a `staysaid://` address.
///
///     staysaid://dictation/start | stop | toggle
///     staysaid://meeting/start | stop | toggle
///     staysaid://open            the main window
///     staysaid://open/dictations | meetings | dictionary | settings | help
public enum ComandoEsterno: Equatable, Sendable {
    public enum Azione: Equatable, Sendable { case avvia, ferma, alterna }

    case dettatura(Azione)
    case riunione(Azione)
    /// The section of the window, with the names the window uses («dettature», «riunioni», «dizionario»,
    /// «impostazioni», «aiuto»); nil: the window as it is.
    case apri(String?)

    /// Nil for anything that is not one of the addresses above.
    /// Case doesn't matter; a trailing slash, the query and the fragment are ignored.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == "staysaid", let prima = url.host()?.lowercased() else { return nil }
        let pezzi = url.path().split(separator: "/").map { $0.lowercased() }
        guard pezzi.count <= 1 else { return nil }
        let seconda = pezzi.first

        switch prima {
        case "dictation", "meeting":
            let azione: Azione
            switch seconda {
            case "start": azione = .avvia
            case "stop": azione = .ferma
            case "toggle": azione = .alterna
            default: return nil
            }
            self = prima == "dictation" ? .dettatura(azione) : .riunione(azione)
        case "open":
            switch seconda {
            case nil: self = .apri(nil)
            case "dictations": self = .apri("dettature")
            case "meetings": self = .apri("riunioni")
            case "dictionary": self = .apri("dizionario")
            case "settings": self = .apri("impostazioni")
            case "help": self = .apri("aiuto")
            default: return nil
            }
        default:
            return nil
        }
    }

    /// True for the commands that touch a recording: they need the person's switch.
    public var vuoleIlPermesso: Bool {
        switch self {
        case .dettatura, .riunione: true
        case .apri: false
        }
    }
}

import Foundation
import VoceCore

extension String {
    /// La scritta nella lingua del Mac. Le chiavi sono le frasi italiane del codice; l'inglese sta in en.lproj
    /// ed e' la lingua di base: la vede chiunque non abbia il Mac in italiano.
    var loc: String { NSLocalizedString(self, comment: "") }

    /// Come `loc`, con i pezzi variabili al posto dei %@.
    func loc(_ pezzi: any CVarArg...) -> String { String(format: loc, arguments: pezzi) }
}

/// La lingua di Staysaid: quella del Mac, oppure una scelta nelle Impostazioni. Cambia al riavvio dell'app.
enum LinguaApp: String, CaseIterable, Identifiable {
    case sistema, en, it
    var id: Self { self }

    var nome: String {
        switch self {
        case .sistema: "Come il Mac".loc
        case .en: "English"
        case .it: "Italiano"
        }
    }

    static var scelta: LinguaApp {
        guard let id = Bundle.main.bundleIdentifier,
              let lingue = UserDefaults.standard.persistentDomain(forName: id)?["AppleLanguages"] as? [String],
              let prima = lingue.first else { return .sistema }
        return prima.hasPrefix("it") ? .it : .en
    }

    func salva() {
        if self == .sistema {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
        }
    }
}

extension TastoDettatura {
    /// Il nome del tasto nella lingua dell'app.
    var nome: String {
        switch self {
        case .commandDestro: "Command destro".loc
        case .optionDestro: "Option destro".loc
        case .controlDestro: "Control destro".loc
        case .fn: "Fn"
        }
    }
}

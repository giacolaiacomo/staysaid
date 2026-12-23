import Foundation
import VoceCore

extension String {
    /// The text in the Mac's language. Keys are the Italian phrases from the code; English lives in en.lproj
    /// and is the base language: anyone whose Mac isn't set to Italian sees it.
    var loc: String { NSLocalizedString(self, comment: "") }

    /// Like `loc`, with the variable parts in place of the %@.
    func loc(_ pezzi: any CVarArg...) -> String { String(format: loc, arguments: pezzi) }
}

/// Staysaid's language: the Mac's, or one chosen in Settings. Takes effect when the app restarts.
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
    /// The key's name in the app's language.
    var nome: String {
        switch self {
        case .commandDestro: "Command destro".loc
        case .optionDestro: "Option destro".loc
        case .controlDestro: "Control destro".loc
        case .fn: "Fn"
        }
    }
}

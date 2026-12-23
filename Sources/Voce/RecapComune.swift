import Foundation
import VoceCore

/// What the meeting reader shows under the audio bar.
enum ModoLettore: Hashable { case testo, recap }

/// Who writes the recap, as chosen in Settings.
enum AutoreScelto: String { case mac, assistente }

/// What the recap tab can offer for a meeting that has no recap yet.
enum ProntoRecap: Equatable {
    /// The model is on this Mac: the tab offers «Riassumi».
    case mac
    /// The model was chosen but isn't downloaded.
    case senzaModello
    /// This build has no engine inside.
    case senzaMotore
    /// The person asks a connected assistant: nothing runs here.
    case assistente
}

import SwiftUI
import VoceCore

/// Settings › Meetings › Recap: on or off, who writes it, which model, when it starts and what it contains.
struct ImpostazioniRecap: View {
    let modelli: [ModelloLocaleRecap]
    /// One download per model, by model id.
    let scarichi: [String: ScaricoRecap]
    /// Memory of this Mac, in GB.
    let ramGB: Int
    /// False in a build made without the engine.
    let motorePresente: Bool

    var body: some View { EmptyView() }
}

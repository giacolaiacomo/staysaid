import SwiftUI
import VoceCore

/// The switch between the transcript and the recap, in the meeting reader.
struct SelettoreLettore: View {
    @Binding var modo: ModoLettore

    var body: some View { EmptyView() }
}

/// The recap of a meeting: its points by kind, each with its minute. A click on a point plays that moment.
struct VistaRecap: View {
    let riunione: Riunione
    let testo: TestoRiunione
    let recap: CoordinatoreRecap
    let pronto: ProntoRecap
    /// Plays from the line with this `TestoRiunione.Riga.id`.
    let ascolta: (Int) -> Void
    /// The colour of a speaker, from the label written in the transcript.
    let colore: (String) -> Color

    var body: some View { EmptyView() }
}

import AppKit
import AVFoundation
import SwiftUI
import VoceCore

/// Impostazioni, scheda «Aiuto»: chi trova un problema o ha un'idea la scrive e preme «Invia». Senza account.
struct SchedaAiuto: View {
    @State private var tipo = Segnalazione.Tipo.problema
    @State private var parole = ""
    @State private var contatto = ""
    @State private var mostraDati = false
    @State private var stato = Stato.scrive
    private enum Stato: Equatable { case scrive, manda, mandata, errore(Segnalazione.Errore) }

    private var vuota: Bool { parole.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        Group { if stato == .mandata { grazie } else { modulo } }
            .scheda(margine: 18)
    }

    private var grazie: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(Circle().fill(Color.vermiglio))
            Text("Ricevuta, grazie.").font(Caratteri.titolo(18, peso: 700))
            Button("Scrivine un'altra") { stato = .scrive }.buttonStyle(PulsanteCapsula(pieno: false)).padding(.top, 4)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }

    private var modulo: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                scelta(.problema, "Qualcosa non va")
                scelta(.idea, "Ho un'idea")
            }

            TextEditor(text: $parole)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 7).padding(.vertical, 9)
                .frame(height: 150)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.carta))
                .overlay(alignment: .topLeading) {
                    if parole.isEmpty {
                        Text((tipo == .problema ? "Cosa stavi facendo e cosa è successo?" : "Cosa vorresti che Staysaid facesse?").loc)
                            .font(.system(size: 14)).foregroundStyle(Color.grigio.opacity(0.8))
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("La tua segnalazione")

            TextField("La tua mail, se vuoi una risposta (facoltativa)".loc, text: $contatto)
                .textFieldStyle(.plain).font(.system(size: 14))
                .padding(.horizontal, 12).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.carta))

            HStack(spacing: 12) {
                Button((stato == .manda ? "Invio…" : "Invia").loc, action: invia)
                    .buttonStyle(PulsanteCapsula())
                    .disabled(vuota || stato == .manda).opacity(vuota || stato == .manda ? 0.5 : 1)
                if case .errore(let e) = stato {
                    Text((e == .troppe ? "Troppi invii di fila: riprova tra un minuto." : "Non è partita. Controlla la connessione e riprova.").loc)
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.vermiglio)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Insieme al testo partono la versione di Staysaid, il modello di Mac e i permessi attivi. Niente dettature, niente riunioni.")
                    .fixedSize(horizontal: false, vertical: true)
                Button((mostraDati ? "Nascondi" : "Vedi cosa parte").loc) { mostraDati.toggle() }
                    .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Color.vermiglio)
                if mostraDati {
                    Text(verbatim: Self.dati.joined(separator: "\n")).font(.system(size: 12)).textSelection(.enabled)
                }
            }
            .font(.system(size: 13)).lineSpacing(2).foregroundStyle(Color.grigio)
        }
    }

    private func scelta(_ t: Segnalazione.Tipo, _ nome: String) -> some View {
        Button(nome.loc) { tipo = t }
            .buttonStyle(PulsanteCapsula(pieno: tipo == t))
            .accessibilityAddTraits(tipo == t ? .isSelected : [])
    }

    private func invia() {
        stato = .manda
        let s = Segnalazione(tipo: tipo, parole: parole, contatto: contatto, dati: Self.dati)
        Task {
            do throws(Segnalazione.Errore) {
                try await s.manda()
                parole = ""
                stato = .mandata
            } catch { stato = .errore(error) }
        }
    }

    /// Solo versioni, permessi e modelli. Niente nomi di microfoni: spesso portano il nome di una persona.
    static var dati: [String] {
        let info = Bundle.main.infoDictionary
        let v = ProcessInfo.processInfo.operatingSystemVersion
        func c(_ si: Bool) -> String { si ? "yes" : "no" }
        func presente(_ url: URL) -> String { c(FileManager.default.fileExists(atPath: url.path)) }
        return [
            "Staysaid: \(info?["CFBundleShortVersionString"] as? String ?? "dev")",
            "macOS: \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
            "Mac: \(sistema("hw.model")), \(sistema("machdep.cpu.brand_string")), \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB",
            "Language: app \(Bundle.main.preferredLocalizations.first ?? "?"), dictation \(Scelte.codiceLingua)",
            "Permissions: microphone \(c(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)), accessibility \(c(AXIsProcessTrusted())), calendar \(c(CalendarioRiunioni.permesso == .fullAccess))",
            "Models: transcription \(presente(Ambiente.modello)), speakers \(presente(Ambiente.modelloParlanti))",
        ]
    }

    private static func sistema(_ nome: String) -> String {
        var n = 0
        guard sysctlbyname(nome, nil, &n, nil, 0) == 0, n > 1 else { return "?" }
        var byte = [UInt8](repeating: 0, count: n)
        guard sysctlbyname(nome, &byte, &n, nil, 0) == 0 else { return "?" }
        return String(decoding: byte.prefix { $0 != 0 }, as: UTF8.self)
    }
}

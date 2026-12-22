import AppKit
import AVFoundation
import SwiftUI
import VoceCore

/// Impostazioni, scheda «Aiuto»: chi trova un problema o ha un'idea la scrive qui. Niente parte da solo.
struct SchedaAiuto: View {
    @State private var tipo = Segnalazione.Tipo.problema
    @State private var parole = ""
    @State private var copiato = false
    @FocusState private var scrive: Bool

    private var segnalazione: Segnalazione { Segnalazione(tipo: tipo, parole: parole, dati: Self.dati) }
    private var vuota: Bool { parole.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach(Segnalazione.Tipo.allCases, id: \.self) { t in
                    Button(t.rawValue.loc) { tipo = t }
                        .buttonStyle(PulsanteCapsula(pieno: tipo == t))
                        .accessibilityAddTraits(tipo == t ? .isSelected : [])
                }
            }

            TextEditor(text: $parole)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .focused($scrive)
                .padding(.horizontal, 7).padding(.vertical, 9)
                .frame(height: 130)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.carta))
                .overlay(alignment: .topLeading) {
                    if parole.isEmpty {
                        Text((tipo == .problema ? "Cosa stavi facendo, cosa ti aspettavi e cosa è successo?" : "Cosa vorresti che Vocely facesse?").loc)
                            .font(.system(size: 14)).foregroundStyle(Color.grigio.opacity(0.8))
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("La tua segnalazione")

            VStack(alignment: .leading, spacing: 5) {
                Text("Si aggiunge in fondo").font(.system(size: 12, weight: .semibold))
                Text(verbatim: Self.dati.joined(separator: "\n"))
                    .font(.system(size: 12)).lineSpacing(2).foregroundStyle(Color.grigio).textSelection(.enabled)
            }

            HStack(spacing: 8) {
                Button("Apri su GitHub") { if let url = segnalazione.indirizzo { NSWorkspace.shared.open(url) } }
                    .buttonStyle(PulsanteCapsula())
                Button((copiato ? "Copiato" : "Copia il testo").loc) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(segnalazione.testo, forType: .string)
                    copiato = true
                    Task { try? await Task.sleep(for: .seconds(1.6)); copiato = false }
                }
                .buttonStyle(PulsanteCapsula(pieno: false))
            }
            .disabled(vuota)
            .opacity(vuota ? 0.5 : 1)

            Text("GitHub apre la pagina già compilata e la mandi tu: serve un account e la vedono tutti, quindi niente nomi o pezzi delle tue riunioni. Senza account, copia il testo e mandalo a chi ti ha dato Vocely.")
                .font(.system(size: 13)).lineSpacing(2).foregroundStyle(Color.grigio)
                .fixedSize(horizontal: false, vertical: true)
        }
        .scheda(margine: 18)
    }

    /// Solo versioni, permessi e modelli. Niente nomi di microfoni: spesso portano il nome di una persona.
    static var dati: [String] {
        let info = Bundle.main.infoDictionary
        let v = ProcessInfo.processInfo.operatingSystemVersion
        func c(_ si: Bool) -> String { si ? "yes" : "no" }
        func presente(_ url: URL) -> String { c(FileManager.default.fileExists(atPath: url.path)) }
        return [
            "Vocely: \(info?["CFBundleShortVersionString"] as? String ?? "dev")",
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

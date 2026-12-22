import Foundation
import VoceCore

// Il server MCP di Staysaid, sullo standard input e output: lo avvia l'assistente (Claude, Cursor…), non Staysaid.
// Legge soltanto le riunioni gia' trascritte. Vedi ServerAssistenti.
let info = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    ?? Bundle(url: URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())?
        .infoDictionary?["CFBundleShortVersionString"] as? String
let server = ServerAssistenti(versione: info ?? "dev")
setvbuf(stdout, nil, _IOLBF, 0)
while let riga = readLine() {
    guard !riga.trimmingCharacters(in: .whitespaces).isEmpty, let risposta = server.rispondi(a: riga) else { continue }
    print(risposta)
}

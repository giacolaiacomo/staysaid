import Foundation
import VoceCore

// The Staysaid MCP server, over standard input and output: started by the assistant (Claude, Cursor…), not by Staysaid.
// Reads already transcribed meetings; the only thing it writes is a meeting's recap. See ServerAssistenti.
let info = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    ?? Bundle(url: URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())?
        .infoDictionary?["CFBundleShortVersionString"] as? String
let server = ServerAssistenti(versione: info ?? "dev")
setvbuf(stdout, nil, _IOLBF, 0)
while let riga = readLine() {
    guard !riga.trimmingCharacters(in: .whitespaces).isEmpty, let risposta = server.rispondi(a: riga) else { continue }
    print(risposta)
}

import Foundation
import Testing
@testable import VoceCore

/// The real engine isn't available in tests: a small Python script takes its place.
@Suite(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
final class ServerRecapTests: Sendable {
    private let cartella: URL
    private let modello: URL
    private let registro: URL

    init() throws {
        cartella = FileManager.default.temporaryDirectory.appendingPathComponent("recap-\(UUID().uuidString)")
        modello = cartella.appendingPathComponent("modello.gguf")
        registro = cartella.appendingPathComponent("motore.pid")
        try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        try Data("finto".utf8).write(to: modello)
    }

    deinit { try? FileManager.default.removeItem(at: cartella) }

    /// Answers with the body it received, so the test sees what arrived.
    private static let finto = #"""
    #!/usr/bin/python3
    import json, os, socketserver, sys
    from http.server import BaseHTTPRequestHandler

    argomenti = sys.argv[1:]
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "argomenti.txt"), "w") as f:
        f.write("\n".join(argomenti))
    porta = int(argomenti[argomenti.index("--port") + 1])
    chiave = os.environ.get("LLAMA_API_KEY", "")

    class Finto(BaseHTTPRequestHandler):
        def rispondi(self, stato, oggetto):
            dati = json.dumps(oggetto).encode("utf-8")
            self.send_response(stato)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(dati)))
            self.end_headers()
            self.wfile.write(dati)

        def do_GET(self):
            self.rispondi(200 if self.path == "/health" else 404, {})

        def do_POST(self):
            corpo = self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode("utf-8")
            if self.path != "/v1/chat/completions":
                self.rispondi(404, {})
            elif not chiave or self.headers.get("Authorization") != "Bearer " + chiave:
                self.rispondi(401, {})
            elif "ROTTO" in json.loads(corpo)["messages"][1]["content"]:
                self.rispondi(500, {})
            else:
                self.rispondi(200, {"choices": [{"message": {"content": corpo}}]})

        def log_message(self, *a):
            pass

    class Server(socketserver.ThreadingTCPServer):
        allow_reuse_address = True
        daemon_threads = True

    Server(("127.0.0.1", porta), Finto).serve_forever()
    """#

    private func script(_ testo: String) throws -> URL {
        let file = cartella.appendingPathComponent("motore-finto")
        try Data(testo.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    /// Starts the fake engine, runs `corpo` and closes it whatever happens.
    private func conMotore(_ corpo: (ServerRecap) async throws -> Void) async throws {
        let server = ServerRecap(eseguibile: try script(Self.finto), modello: modello, registro: registro)
        do {
            try await server.avvia()
            try await corpo(server)
        } catch {
            await server.chiudi()
            throw error
        }
        await server.chiudi()
    }

    private func oggetto(_ testo: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(testo.utf8)) as? [String: Any])
    }

    private func pidNelRegistro() throws -> pid_t {
        let righe = try String(contentsOf: registro, encoding: .utf8).split(separator: "\n")
        return try #require(righe.first.flatMap { pid_t($0) })
    }

    /// Waits for the process to be gone, for five seconds at most.
    private func sparisce(_ pid: pid_t) async throws -> Bool {
        let limite = ContinuousClock.now + .seconds(5)
        while kill(pid, 0) == 0 {
            if ContinuousClock.now > limite { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func senzaMotoreOSenzaModelloLoDice() async throws {
        let assente = cartella.appendingPathComponent("non-esiste")
        let senzaMotore = ServerRecap(eseguibile: assente, modello: modello)
        await #expect(throws: ErroreRecap.motoreAssente) { try await senzaMotore.avvia() }
        let senzaModello = ServerRecap(eseguibile: try script(Self.finto), modello: assente)
        await #expect(throws: ErroreRecap.modelloAssente) { try await senzaModello.avvia() }
        await senzaMotore.chiudi()
        await senzaModello.chiudi()
    }

    @Test func rispondeEMandaTuttaLaDomanda() async throws {
        try await conMotore { server in
            let arrivato = try self.oggetto(try await server.rispondi(
                DomandaRecap(sistema: "Sei preciso.", richiesta: "Che cosa si è deciso?", massimo: 321, temperatura: 0.5)))
            let messaggi = try #require(arrivato["messages"] as? [[String: String]])
            #expect(messaggi == [["role": "system", "content": "Sei preciso."], ["role": "user", "content": "Che cosa si è deciso?"]])
            #expect(arrivato["max_tokens"] as? Int == 321)
            #expect(arrivato["temperature"] as? Double == 0.5)
            #expect(arrivato["cache_prompt"] as? Bool == false)
        }
    }

    @Test func loSchemaArrivaSoloSeCe() async throws {
        let schema = #"{"type":"object","properties":{"riga":{"type":"integer"},"testo":{"type":"string"},"chi":{"type":"string"}},"required":["riga","testo"]}"#
        try await conMotore { server in
            let con = try await server.rispondi(DomandaRecap(sistema: "s", richiesta: "r", schema: Data(schema.utf8), massimo: 10))
            let formato = try #require(try self.oggetto(con)["response_format"] as? [String: Any])
            #expect(formato["type"] as? String == "json_schema")
            let dentro = try #require(formato["json_schema"] as? [String: Any])
            let ricevuto = try #require(dentro["schema"] as? [String: Any])
            let atteso = try self.oggetto(schema)
            #expect(NSDictionary(dictionary: ricevuto).isEqual(to: atteso))
            // The model writes the fields in this order: it must be the one of the schema.
            #expect(con.contains(schema))

            let senza = try await server.rispondi(DomandaRecap(sistema: "s", richiesta: "r", massimo: 10))
            let chiavi = try self.oggetto(senza).keys
            #expect(!chiavi.contains("response_format"))
        }
    }

    @Test func laChiaveViaggiaNellIntestazioneENonNegliArgomenti() async throws {
        try await conMotore { server in
            // The fake engine says 401 to a wrong or missing key.
            _ = try await server.rispondi(DomandaRecap(sistema: "s", richiesta: "r", massimo: 10))
            let argomenti = try String(contentsOf: self.cartella.appendingPathComponent("argomenti.txt"), encoding: .utf8)
                .split(separator: "\n").map(String.init)
            let host = try #require(argomenti.firstIndex(of: "--host"))
            #expect(argomenti[host + 1] == "127.0.0.1")
            let cache = try #require(argomenti.firstIndex(of: "--cache-ram"))
            #expect(argomenti[cache + 1] == "0")
            #expect(!argomenti.contains { $0.contains("api-key") })
            #expect(!argomenti.contains { $0.wholeMatch(of: /[0-9a-f]{64}/) != nil })
        }
    }

    @Test func unRifiutoPortaLoStato() async throws {
        try await conMotore { server in
            await #expect(throws: ErroreRecap.rifiutata(500)) {
                try await server.rispondi(DomandaRecap(sistema: "s", richiesta: "ROTTO", massimo: 10))
            }
        }
    }

    @Test func chiudereFermaIlProcessoEToglieIlRegistro() async throws {
        let server = ServerRecap(eseguibile: try script(Self.finto), modello: modello, registro: registro)
        try await server.avvia()
        let pid = Result { try pidNelRegistro() }
        await server.chiudi()
        #expect(try await sparisce(try pid.get()))
        #expect(!FileManager.default.fileExists(atPath: registro.path))
        await server.chiudi()
        #expect(!FileManager.default.fileExists(atPath: registro.path))
    }

    @Test func unMotoreCheEsceSubitoNonParte() async throws {
        let server = ServerRecap(eseguibile: try script("#!/bin/sh\nexit 1\n"), modello: modello, registro: registro)
        await #expect(throws: ErroreRecap.nonParte) { try await server.avvia() }
        #expect(!FileManager.default.fileExists(atPath: registro.path))
        await server.chiudi()
    }

    @Test func unMotoreMutoVieneFermato() async throws {
        let filePid = cartella.appendingPathComponent("pid.txt")
        let server = ServerRecap(eseguibile: try script("#!/bin/sh\necho $$ > '\(filePid.path)'\nexec /bin/sleep 60\n"),
                                 modello: modello, registro: registro, attesaAvvio: .milliseconds(600))
        await #expect(throws: ErroreRecap.nonParte) { try await server.avvia() }
        let scritto = try String(contentsOf: filePid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(pid_t(scritto))
        #expect(try await sparisce(pid))
        #expect(!FileManager.default.fileExists(atPath: registro.path))
        await server.chiudi()
    }

    @Test func senzaAvvioNonRisponde() async throws {
        let server = ServerRecap(eseguibile: try script(Self.finto), modello: modello)
        await #expect(throws: ErroreRecap.nonParte) {
            try await server.rispondi(DomandaRecap(sistema: "s", richiesta: "r", massimo: 10))
        }
        await server.chiudi()
    }

    @Test func spegneSoloIlMotoreRimasto() throws {
        let copia = cartella.appendingPathComponent("staysaid-recap")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: copia)
        // macOS kills at launch a system program that runs from another folder: signed ad hoc, the copy is a program like any other.
        let firma = Process()
        firma.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        firma.arguments = ["--force", "--sign", "-", copia.path]
        firma.standardError = FileHandle.nullDevice
        try firma.run()
        firma.waitUntilExit()
        try #require(firma.terminationStatus == 0)

        let rimasto = Process()
        rimasto.executableURL = copia
        rimasto.arguments = ["60"]
        try rimasto.run()
        defer { rimasto.terminate() }
        try Data("\(rimasto.processIdentifier)\n\(copia.path)\n".utf8).write(to: registro)
        ServerRecap.spegniRimasto(registro: registro, eseguibile: copia)
        rimasto.waitUntilExit()
        // Ended by our SIGTERM: not because its sixty seconds were over, nor by the system refusing to run the copy (SIGKILL).
        #expect(rimasto.terminationReason == .uncaughtSignal)
        #expect(rimasto.terminationStatus == SIGTERM)
        #expect(!FileManager.default.fileExists(atPath: registro.path))

        // The pid now belongs to another program: it is left alone.
        let altro = Process()
        altro.executableURL = URL(fileURLWithPath: "/bin/sleep")
        altro.arguments = ["60"]
        try altro.run()
        defer { altro.terminate(); altro.waitUntilExit() }
        try Data("\(altro.processIdentifier)\n\(copia.path)\n".utf8).write(to: registro)
        ServerRecap.spegniRimasto(registro: registro, eseguibile: copia)
        #expect(altro.isRunning)
        #expect(kill(altro.processIdentifier, 0) == 0)
        #expect(!FileManager.default.fileExists(atPath: registro.path))
    }
}

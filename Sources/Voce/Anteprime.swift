import AppKit
import SwiftUI
import VoceCore

/// Renders the screens to PNG files, to look at them without opening the real app.
/// Usage: `Voce --anteprima <folder>` with `STAYSAID_DATI=<test folder>`; it doesn't touch the real data.
@MainActor
enum Anteprime {
    static var richieste: URL? {
        guard let i = CommandLine.arguments.firstIndex(of: "--anteprima"), CommandLine.arguments.count > i + 1 else { return nil }
        return URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
    }

    /// True while the preview of the recap is rendered: the meeting reader then opens on its recap tab.
    static var apreRecap = false

    static func rendi(in cartella: URL) async {
        try? FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        seminaRiunioni(testi: cartella)
        let ambiente = Ambiente()
        await semina(ambiente)
        // Voice suggestions show up even without the model: the fake voice prints are already on disk.
        ambiente.trascrizione?.calcolatoreImpronte = { ImpronteFinte() }
        for sezione in ["dettature", "riunioni", "cerca", "dizionario", "parola", "rapidi", "impostazioni", "impostazioni-recap", "aiuto", "avanzate", "lettore", "recap", "correggi", "voci", "revisione"] {
            apreRecap = sezione == "recap"
            await scatta(FinestraVoce(ambiente: ambiente, apri: sezione), nome: "finestra-\(sezione)", in: cartella)
            // The settings pages and the recap are longer than the window: a tall shot shows them whole.
            if ["impostazioni", "impostazioni-recap", "avanzate", "voci", "recap"].contains(sezione) {
                await scatta(FinestraVoce(ambiente: ambiente, apri: sezione), nome: "finestra-\(sezione)-intera", in: cartella,
                             misura: NSSize(width: 980, height: 1_240))
            }
            apreRecap = false
        }
        let preparazione = Preparazione(modelli: Ambiente.modelliRemoti)
        for (passo, fase) in (0...9).map({ (0, $0) }) + [(1, 9), (2, 9), (3, 9), (4, 9), (5, 9), (6, 9)] {
            await scatta(Benvenuto(preparazione: preparazione, passoIniziale: passo, faseIniziale: fase)
                .foregroundStyle(Color.inchiostro).environment(\.colorScheme, .light).tint(.vermiglio),
                         nome: "avvio-\(passo)-\(fase)", in: cartella)
        }
        if let riunioni = ambiente.riunioni {
            // The exports of the first made-up meeting, to look at next to the screens.
            if let riunione = riunioni.riunioni.first, let file = riunione.testo,
               let markdown = try? String(contentsOfFile: file, encoding: .utf8) {
                let testo = TestoRiunione.leggi(markdown)
                let tempi = await riunioni.tempi(per: riunione.id)
                try? Sottotitoli.srt(testo: testo, tempi: tempi, nome: { $0 })
                    .write(to: cartella.appendingPathComponent("riunione.srt"), atomically: true, encoding: .utf8)
                try? PdfRiunione.dati(titolo: riunione.titolo, sottotitolo: riunione.inizio.formatted(date: .long, time: .shortened),
                                      testo: testo, nome: { $0 })
                    .write(to: cartella.appendingPathComponent("riunione.pdf"))
            }
            await scatta(PannelloMenu(coordinatore: ambiente.coordinatore, riunioni: riunioni, trascrizione: ambiente.trascrizione, apri: { _ in }),
                         nome: "pannello", in: cartella, misura: NSSize(width: 292, height: 380))
        }
    }

    /// Made-up meetings in the test store: text, word timings and waveform, no audio.
    private static func seminaRiunioni(testi: URL) {
        guard let dati = ProcessInfo.processInfo.environment["STAYSAID_DATI"] else { return }
        let archivio = URL(fileURLWithPath: dati).appendingPathComponent("riunioni")
        try? FileManager.default.removeItem(at: archivio)
        let battute: [(Int, String, String)] = [
            (3, "Tu", "Morning everyone. Let's start with the delivery schedule, then the numbers."),
            (11, "Sara", "News on the schedule: the supplier confirmed the date, so we can keep delivery on the twentieth."),
            (24, "Tu", "Great. Then we take the risk off the list and tell the client today."),
            (31, "Persona 3", "I'd wait until tomorrow, I want to see it in writing first."),
            (40, "Sara", "Fine, the written confirmation comes in today. Moving on to the quarter's numbers."),
            (52, "Tu", "Go ahead."),
        ]
        let finte: [(nome: String, app: String, ore: Double, minuti: Double, stato: String)] = [
            ("Weekly sync", "Google Meet", 2, 25, "fatta"), ("Bianchi Studio", "WhatsApp", 3.2, 12, "fatta"),
            ("Customer interview", "Zoom", 4, 48, "daFare"), ("Pricing review", "Zoom", 28, 23, "fatta"), ("Design critique", "Google Meet", 30, 39, "fatta"),
        ]
        for (n, f) in finte.enumerated() {
            let id = "1A2B3C4\(n)-0000-4000-8000-000000000000"
            let dir = archivio.appendingPathComponent("finta-\(n)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let testo = testi.appendingPathComponent("riunione-finta-\(n).md")
            let righe = "# \(f.nome)\n\nRiunione: 1a2b3c4\(n)\n\n" + battute.map { "[00:\(String(format: "%02d", $0.0))] **\($0.1):** \($0.2)" }.joined(separator: "\n") + "\n"
            try? righe.write(to: testo, atomically: true, encoding: .utf8)
            let inizio = Date().addingTimeInterval(-f.ore * 3600).timeIntervalSinceReferenceDate
            let json = "{\"id\":\"\(id)\",\"inizio\":\(inizio),\"app\":\"\(f.app)\",\"durata\":\(f.minuti * 60),\"stato\":\"completa\",\"trascrizione\":\"\(f.stato)\",\"nome\":\"\(f.nome)\",\"testo\":\"\(testo.path)\",\"persone\":\(n == 1 ? "{\"2\":\"Sara\",\"3\":\"Luca\"}" : "{\"2\":\"Sara\"}")}"
            try? Data(json.utf8).write(to: dir.appendingPathComponent("riunione.json"))
            // Persona 3 of the latest meeting has the same voice as «Luca» in another one: the reader suggests it.
            let voci = VociRiunione(modello: ImpronteCoreML.nomeModello, impronte: ["2": [1, 0, 0], "3": [0, 1, 0]])
            try? voci.scrivi(in: dir)
            if n == 0 { try? recapFinto(TestoRiunione.leggi(righe)).scrivi(in: dir) }
            var seme = UInt64(n * 7 + 3)
            func caso() -> Float { seme = seme &* 6364136223846793005 &+ 1442695040888963407; return Float(seme >> 40) / Float(1 << 24) }
            var tu = false
            let livelli = (0..<OndaRiunione.barre).map { _ in caso() < 0.12 ? Float(0.06) : 0.25 + 0.75 * caso() }
            let chi = (0..<OndaRiunione.barre).map { k -> Bool in if k % 9 == 0 { tu = caso() < 0.45 }; return tu }
            // A minute of silence per track plus word timings: the reader looks as it does with a real meeting.
            let campioni = 16_000 * 60
            var wav = Data("RIFF".utf8)
            func numero<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
            wav += numero(UInt32(36 + campioni * 2)) + Data("WAVEfmt ".utf8) + numero(UInt32(16)) + numero(UInt16(1)) + numero(UInt16(1))
            wav += numero(UInt32(16_000)) + numero(UInt32(32_000)) + numero(UInt16(2)) + numero(UInt16(16)) + Data("data".utf8) + numero(UInt32(campioni * 2))
            wav += Data(count: campioni * 2)
            for traccia in ["microfono", "sistema"] { try? wav.write(to: dir.appendingPathComponent("\(traccia).wav")) }
            let tempi = battute.map { b -> [String: Any] in
                let parole = b.2.split(separator: " ").count
                return ["inizio": Double(b.0), "fine": Double(b.0) + Double(parole) * 0.35, "tempi": (0..<parole).map { Double(b.0) + Double($0) * 0.35 }]
            }
            if let dati = try? JSONSerialization.data(withJSONObject: tempi) { try? dati.write(to: dir.appendingPathComponent(TempiBattuta.nomeFile)) }
            if let onda = try? JSONEncoder().encode(OndaRiunione(livelli: livelli, tu: chi)) { try? onda.write(to: dir.appendingPathComponent(OndaRiunione.nomeFile)) }
        }
    }

    /// The recap of the first made-up meeting, in the language of its transcript: each point is tied to the line that says it.
    private static func recapFinto(_ testo: TestoRiunione) -> RecapRiunione {
        func punto(_ tipo: PuntoRecap.Tipo, _ frase: String, chi: String? = nil, riga: Int, daControllare: Bool? = nil) -> PuntoRecap {
            PuntoRecap(tipo: tipo, testo: frase, chi: chi, riga: testo.righe[riga].id, secondi: testo.righe[riga].tempo, daControllare: daControllare)
        }
        return RecapRiunione(
            autore: .mac(modello: "Gemma 4 E4B"),
            punti: [
                punto(.decisione, "Delivery stays on the twentieth.", riga: 1),
                punto(.decisione, "The delivery risk comes off the list.", riga: 2),
                punto(.compito, "Tell the client the date is confirmed", chi: "Tu", riga: 2),
                punto(.compito, "Check the written confirmation before the client is told", chi: "Persona 3", riga: 3, daControllare: true),
                punto(.compito, "Get the supplier's written confirmation in today", chi: "Sara", riga: 4),
                punto(.domanda, "Tell the client today, or wait until tomorrow?", riga: 3),
                punto(.punto, "The supplier confirmed the delivery date, so the schedule holds.", riga: 1),
                punto(.punto, "Someone would rather wait for the written confirmation before telling the client.", riga: 3),
                punto(.punto, "The numbers for the quarter come after the delivery schedule.", riga: 0),
            ],
            riassunto: "The supplier confirmed the date, so delivery stays on the twentieth. The written confirmation arrives today, then the numbers for the quarter.",
            impronta: RecapRiunione.impronta(di: testo))
    }

    private static func semina(_ ambiente: Ambiente) async {
        guard await ambiente.archivio.dettature().isEmpty else { return }
        let testi = [
            "Hi Sara, confirming tomorrow's meeting at ten. I'll bring the updated numbers for the quarter.",
            "Add a test for the case where the file is empty, then run the full check again.",
            "Remind me to call the plumber before Friday.",
            "The proposal works, but I'd move delivery by a week: the supplier hasn't confirmed timing yet and I don't want to promise a date we can't keep.",
        ]
        for (n, testo) in testi.enumerated() {
            let d = Dettatura(data: Date().addingTimeInterval(-Double(n) * 5_400 - 600), durata: Double(6 + n * 7), testo: testo)
            try? await ambiente.archivio.salva(d)
        }
        try? await ambiente.archivio.salva(Dizionario(voci: [
            ("stei sed", "Staysaid"),
            ("stay said", "Staysaid"),
            ("sarah", "Sara"),
            ("cooper netis", "Kubernetes"),
            ("cuber netes", "Kubernetes"),
            ("coo burnettes", "Kubernetes"),
            ("cohere ai", "Cohere"),
            ("bianki studio", "Bianchi Studio"),
            ("edging", "hedging"),
            ("in co terms", "Incoterms"),
            ("post gress", "Postgres"),
            ("post grey", "Postgres"),
            ("figma jam", "FigJam"),
            ("okay are", "OKR"),
            ("okay ours", "OKRs"),
            ("type script", "TypeScript"),
            ("grafana loci", "Grafana Loki"),
            ("next js", "Next.js"),
            ("not ion", "Notion"),
            ("sir sha", "Saoirse"),
            ("sersha", "Saoirse"),
            ("tail scale", "Tailscale"),
            ("arrr", "ARR"),
            ("dee dupe", "dedupe"),
            ("jason schema", "JSON Schema"),
            ("ebita", "EBITDA"),
            ("a bit da", "EBITDA"),
            ("get hub", "GitHub"),
            ("x code", "Xcode"),
        ].map { VoceDizionario(sentito: $0.0, scritto: $0.1) }))
        await ambiente.coordinatore.ricarica()
    }

    private static func scatta(_ vista: some View, nome: String, in cartella: URL,
                               misura: NSSize = NSSize(width: 980, height: 660)) async {
        let ospite = NSHostingView(rootView: vista.frame(width: misura.width, height: misura.height))
        let finestra = NSWindow(contentRect: NSRect(origin: .zero, size: misura), styleMask: [.borderless],
                                backing: .buffered, defer: false)
        finestra.appearance = NSAppearance(named: .aqua)
        finestra.backgroundColor = NSColor(srgbRed: 0xF4 / 255, green: 0xF0 / 255, blue: 0xEA / 255, alpha: 1)
        finestra.contentView = ospite
        finestra.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        finestra.orderBack(nil)
        // Views load their data and finish their entrance animations.
        try? await Task.sleep(for: .milliseconds(900))
        ospite.layoutSubtreeIfNeeded()
        guard let foto = ospite.bitmapImageRepForCachingDisplay(in: ospite.bounds) else { return }
        ospite.cacheDisplay(in: ospite.bounds, to: foto)
        try? foto.representation(using: .png, properties: [:])?.write(to: cartella.appendingPathComponent("\(nome).png"))
        finestra.orderOut(nil)
    }
}

/// Previews have no voice model: it's enough for the feature to look enabled.
private struct ImpronteFinte: CalcolatoreImpronte {
    func impronte(wav: URL, tratti: [Int: [TrattoVoce]]) async throws -> [Int: [Float]] { [:] }
}

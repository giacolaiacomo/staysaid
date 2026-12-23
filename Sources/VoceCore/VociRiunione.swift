import Foundation

/// The voice prints of a meeting's voices, in the file `voci.json` inside its folder.
/// They stay on this Mac: they don't go into `Riunione`, into feedback reports or into the server for assistants.
public struct VociRiunione: Codable, Equatable, Sendable {
    public static let nomeFile = "voci.json"
    /// The model that computed the voice prints: prints from different models aren't compared.
    public var modello: String
    /// «Persona N» number (as a string, for the JSON) → voice print.
    public var impronte: [String: [Float]]
    /// Person number → suggested names the user has rejected.
    public var rifiutate: [String: [String]]

    public init(modello: String, impronte: [String: [Float]] = [:], rifiutate: [String: [String]] = [:]) {
        self.modello = modello; self.impronte = impronte; self.rifiutate = rifiutate
    }

    /// Nil if the file is missing or unreadable.
    public static func leggi(in cartella: URL) -> VociRiunione? {
        guard let dati = try? Data(contentsOf: cartella.appendingPathComponent(nomeFile)) else { return nil }
        return try? JSONDecoder().decode(VociRiunione.self, from: dati)
    }
    /// Atomic write, readable only by the user (0600).
    public func scrivi(in cartella: URL) throws {
        let file = cartella.appendingPathComponent(Self.nomeFile)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    public static func cancella(in cartella: URL) {
        try? FileManager.default.removeItem(at: cartella.appendingPathComponent(nomeFile))
    }
}

/// A voice the user has named in a meeting.
public struct VoceNota: Equatable, Sendable {
    public let nome: String
    public let impronta: [Float]
    public init(nome: String, impronta: [Float]) { self.nome = nome; self.impronta = impronta }
}

/// «Persona `numero` sounds like `nome`»: shown, never applied automatically.
public struct PropostaVoce: Equatable, Sendable, Identifiable {
    public let numero: Int
    public let nome: String
    public let somiglianza: Float
    public var id: Int { numero }
    public init(numero: Int, nome: String, somiglianza: Float) { self.numero = numero; self.nome = nome; self.somiglianza = somiglianza }
}

/// A pending suggestion, with a sentence from that voice: confirm it without opening the meeting.
public struct VoceDaConfermare: Identifiable, Equatable, Sendable {
    public let riunione: UUID
    public let proposta: PropostaVoce
    /// That person's longest line, and its second in the audio.
    public let estratto: String
    public let tempo: TimeInterval
    /// Where it ends in the audio: the start of the next line, 15 seconds at most.
    public let fine: TimeInterval
    public var id: String { "\(riunione.uuidString)-\(proposta.numero)" }
    public init(riunione: UUID, proposta: PropostaVoce, estratto: String, tempo: TimeInterval, fine: TimeInterval) {
        self.riunione = riunione; self.proposta = proposta; self.estratto = estratto; self.tempo = tempo; self.fine = fine
    }
}

/// A voice the app can recognize: the name and how many meetings have its voice print.
public struct VoceConosciuta: Equatable, Sendable, Identifiable {
    public let nome: String
    public let riunioni: Int
    public var id: String { nome }
    public init(nome: String, riunioni: Int) { self.nome = nome; self.riunioni = riunioni }
}

public enum ConfrontoVoci {
    /// Minimum similarity to suggest a name. Measured on seven meetings: same person never below 0.69, different people never above 0.50.
    public static let soglia: Float = 0.60
    /// Seconds of clean speech below which a person gets no voice print.
    public static let voceMinima: TimeInterval = 40

    /// Cosine between two voice prints; 0 if empty or of different length.
    public static func somiglianza(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var prodotto: Float = 0, normaA: Float = 0, normaB: Float = 0
        for (x, y) in zip(a, b) {
            prodotto += x * y; normaA += x * x; normaB += y * y
        }
        guard normaA > 0, normaB > 0 else { return 0 }
        return prodotto / (normaA.squareRoot() * normaB.squareRoot())
    }

    /// The segments of each «Persona N» from the freshly composed lines. See the brief for the `confronto` piece.
    public static func tratti(da battute: [Battuta]) -> [Int: [TrattoVoce]] {
        puliti(battute.map { battuta -> Intervento in
            if case .persona(let numero) = battuta.parlante { return (numero, battuta.inizio, battuta.fine) }
            return (nil, battuta.inizio, battuta.fine)
        })
    }

    /// The same for an already transcribed meeting, from its Markdown and `battute.json`. Nil if they don't match.
    public static func tratti(markdown: String, tempi: [TempiBattuta], persone: [String: String]) -> [Int: [TrattoVoce]]? {
        let righe = TestoRiunione.leggi(markdown).righe.filter { $0.chi != nil }
        // With a different count, the times would end up on someone else's voice.
        guard righe.count == tempi.count else { return nil }
        return puliti(zip(righe, tempi).map { riga, tempo -> Intervento in
            (numero(di: riga.chi, persone: persone), tempo.inizio, tempo.fine)
        })
    }

    /// For meetings transcribed before `battute.json` existed: from the Markdown alone, which has each line's start
    /// to the second. The end is the start of the next line, 20 seconds at most; edges are trimmed because they're uncertain.
    public static func tratti(markdown: String, persone: [String: String]) -> [Int: [TrattoVoce]] {
        let righe = TestoRiunione.leggi(markdown).righe.filter { $0.chi != nil }
        return puliti(righe.indices.map { i -> Intervento in
            let inizio = righe[i].tempo
            let dopo = i + 1 < righe.count ? righe[i + 1].tempo : inizio + 10
            return (numero(di: righe[i].chi, persone: persone), inizio + 0.5, max(inizio + 0.5, min(dopo, inizio + 20) - 1))
        })
    }

    /// A person's longest line: enough to recognize them at a glance.
    public static func estratto(markdown: String, numero: Int, persone: [String: String]) -> (testo: String, tempo: TimeInterval, fine: TimeInterval)? {
        let righe = TestoRiunione.leggi(markdown).righe.filter { $0.chi != nil }
        let sue = righe.indices.filter { self.numero(di: righe[$0].chi, persone: persone) == numero }
        // On a tie the first wins: the order must not change between one read and the next.
        guard let i = sue.max(by: { (righe[$0].testo.count, -$0) < (righe[$1].testo.count, -$1) }) else { return nil }
        let dopo = i + 1 < righe.count ? righe[i + 1].tempo : righe[i].tempo + 15
        return (righe[i].testo, righe[i].tempo, max(righe[i].tempo + 2, min(dopo, righe[i].tempo + 15)))
    }

    private static func numero(di chi: String?, persone: [String: String]) -> Int? {
        if let generico = chi.flatMap(numeroGenerico) { return generico }
        // A name given to two people doesn't say whose voice it is.
        let chiavi = persone.filter { $0.value == chi }.map(\.key)
        return chiavi.count == 1 ? Int(chiavi[0]) : nil
    }

    /// Named voices from the other meetings.
    public static func note(da riunioni: [(riunione: Riunione, voci: VociRiunione)], esclusa: UUID, modello: String) -> [VoceNota] {
        var trovate: [VoceNota] = []
        for (riunione, voci) in riunioni where riunione.id != esclusa && voci.modello == modello {
            for (numero, grezzo) in (riunione.persone ?? [:]).sorted(by: { $0.key < $1.key }) {
                guard let nome = nomeVero(grezzo), let impronta = voci.impronte[numero], !impronta.isEmpty else { continue }
                trovate.append(VoceNota(nome: nome, impronta: impronta))
            }
        }
        return trovate
    }

    /// Suggestions for a meeting's still unnamed people.
    public static func proposte(riunione: Riunione, voci: VociRiunione, note: [VoceNota]) -> [PropostaVoce] {
        let presi = Set((riunione.persone ?? [:]).values.compactMap { nomeVero($0)?.lowercased() })
        let nomi = Set(note.map(\.nome)).sorted()
        // By name: the same known voice isn't suggested to two people.
        var migliori: [String: PropostaVoce] = [:]
        for numero in voci.impronte.keys.compactMap({ Int($0) }).sorted() {
            let chiave = String(numero)
            guard nomeVero(riunione.persone?[chiave]) == nil, let impronta = voci.impronte[chiave] else { continue }
            let rifiutati = voci.rifiutate[chiave] ?? []
            var scelta: PropostaVoce?
            for nome in nomi where !rifiutati.contains(nome) && !presi.contains(nome.lowercased()) {
                let punti = note.filter { $0.nome == nome }.map { somiglianza(impronta, $0.impronta) }.max() ?? 0
                if punti >= soglia, punti > (scelta?.somiglianza ?? 0) {
                    scelta = PropostaVoce(numero: numero, nome: nome, somiglianza: punti)
                }
            }
            if let scelta, scelta.somiglianza > (migliori[scelta.nome]?.somiglianza ?? 0) { migliori[scelta.nome] = scelta }
        }
        return migliori.values.sorted { $0.numero < $1.numero }
    }

    /// Who speaks in an interval; `persona` nil for someone with no voice print who still covers others' speech.
    private typealias Intervento = (persona: Int?, inizio: TimeInterval, fine: TimeInterval)

    /// Removes overlaps with others, fragments under 1 s and people with too little speech.
    private static func puliti(_ interventi: [Intervento]) -> [Int: [TrattoVoce]] {
        var tratti: [Int: [TrattoVoce]] = [:]
        for intervento in interventi {
            guard let persona = intervento.persona else { continue }
            var pezzi = [TrattoVoce(inizio: intervento.inizio, fine: intervento.fine)]
            for altro in interventi where altro.persona != persona {
                pezzi = pezzi.flatMap { pezzo -> [TrattoVoce] in
                    guard altro.inizio < pezzo.fine, altro.fine > pezzo.inizio else { return [pezzo] }
                    return [TrattoVoce(inizio: pezzo.inizio, fine: altro.inizio), TrattoVoce(inizio: altro.fine, fine: pezzo.fine)]
                        .filter { $0.fine > $0.inizio }
                }
            }
            tratti[persona, default: []] += pezzi.filter { $0.fine - $0.inizio >= 1 }
        }
        return tratti.filter { $0.value.reduce(into: TimeInterval(0)) { $0 += $1.fine - $1.inizio } >= voceMinima }
    }

    /// N of «Persona N» or «Person N»: a label, not a name.
    private static func numeroGenerico(_ nome: String) -> Int? {
        let pezzi = nome.split(separator: " ")
        guard pezzi.count == 2, pezzi[0] == "Persona" || pezzi[0] == "Person" else { return nil }
        return Int(pezzi[1])
    }

    private static func nomeVero(_ nome: String?) -> String? {
        guard let pulito = nome?.trimmingCharacters(in: .whitespacesAndNewlines), !pulito.isEmpty,
              numeroGenerico(pulito) == nil else { return nil }
        return pulito
    }
}

import Foundation

/// Le impronte delle voci di una riunione, nel file `voci.json` dentro la sua cartella.
/// Restano su questo Mac: non entrano in `Riunione`, nelle segnalazioni ne' nel server per gli assistenti.
public struct VociRiunione: Codable, Equatable, Sendable {
    public static let nomeFile = "voci.json"
    /// Il modello che ha calcolato le impronte: impronte di modelli diversi non si confrontano.
    public var modello: String
    /// Numero di «Persona N» (come stringa, per il JSON) → impronta.
    public var impronte: [String: [Float]]
    /// Numero di persona → nomi proposti a cui l'utente ha detto no.
    public var rifiutate: [String: [String]]

    public init(modello: String, impronte: [String: [Float]] = [:], rifiutate: [String: [String]] = [:]) {
        self.modello = modello; self.impronte = impronte; self.rifiutate = rifiutate
    }

    /// Nil se il file manca o non si legge.
    public static func leggi(in cartella: URL) -> VociRiunione? {
        guard let dati = try? Data(contentsOf: cartella.appendingPathComponent(nomeFile)) else { return nil }
        return try? JSONDecoder().decode(VociRiunione.self, from: dati)
    }
    /// Scrittura atomica, leggibile solo dall'utente (0600).
    public func scrivi(in cartella: URL) throws {
        let file = cartella.appendingPathComponent(Self.nomeFile)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    public static func cancella(in cartella: URL) {
        try? FileManager.default.removeItem(at: cartella.appendingPathComponent(nomeFile))
    }
}

/// Una voce a cui l'utente ha dato un nome in una riunione.
public struct VoceNota: Equatable, Sendable {
    public let nome: String
    public let impronta: [Float]
    public init(nome: String, impronta: [Float]) { self.nome = nome; self.impronta = impronta }
}

/// «Persona `numero` sembra `nome`»: si mostra, non si applica da sola.
public struct PropostaVoce: Equatable, Sendable, Identifiable {
    public let numero: Int
    public let nome: String
    public let somiglianza: Float
    public var id: Int { numero }
    public init(numero: Int, nome: String, somiglianza: Float) { self.numero = numero; self.nome = nome; self.somiglianza = somiglianza }
}

/// Una proposta in attesa, con una frase di quella voce: si conferma senza aprire la riunione.
public struct VoceDaConfermare: Identifiable, Equatable, Sendable {
    public let riunione: UUID
    public let proposta: PropostaVoce
    /// La battuta piu' lunga di quella persona, e il suo secondo nell'audio.
    public let estratto: String
    public let tempo: TimeInterval
    /// Dove finisce nell'audio: l'inizio della battuta dopo, al massimo 15 secondi.
    public let fine: TimeInterval
    public var id: String { "\(riunione.uuidString)-\(proposta.numero)" }
    public init(riunione: UUID, proposta: PropostaVoce, estratto: String, tempo: TimeInterval, fine: TimeInterval) {
        self.riunione = riunione; self.proposta = proposta; self.estratto = estratto; self.tempo = tempo; self.fine = fine
    }
}

/// Una voce che l'app sa riconoscere: il nome e in quante riunioni ha la sua impronta.
public struct VoceConosciuta: Equatable, Sendable, Identifiable {
    public let nome: String
    public let riunioni: Int
    public var id: String { nome }
    public init(nome: String, riunioni: Int) { self.nome = nome; self.riunioni = riunioni }
}

public enum ConfrontoVoci {
    /// Somiglianza minima per proporre un nome. Misurata su sette riunioni: stessa persona mai sotto 0,69, persone diverse mai sopra 0,50.
    public static let soglia: Float = 0.60
    /// Secondi di voce pulita sotto i quali una persona non ha impronta.
    public static let voceMinima: TimeInterval = 40

    /// Coseno tra due impronte; 0 se sono vuote o di lunghezza diversa.
    public static func somiglianza(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var prodotto: Float = 0, normaA: Float = 0, normaB: Float = 0
        for (x, y) in zip(a, b) {
            prodotto += x * y; normaA += x * x; normaB += y * y
        }
        guard normaA > 0, normaB > 0 else { return 0 }
        return prodotto / (normaA.squareRoot() * normaB.squareRoot())
    }

    /// I tratti di ogni «Persona N» dalle battute appena composte. Vedi il brief del pezzo `confronto`.
    public static func tratti(da battute: [Battuta]) -> [Int: [TrattoVoce]] {
        puliti(battute.map { battuta -> Intervento in
            if case .persona(let numero) = battuta.parlante { return (numero, battuta.inizio, battuta.fine) }
            return (nil, battuta.inizio, battuta.fine)
        })
    }

    /// Lo stesso per una riunione gia' trascritta, dal suo Markdown e da `battute.json`. Nil se non combaciano.
    public static func tratti(markdown: String, tempi: [TempiBattuta], persone: [String: String]) -> [Int: [TrattoVoce]]? {
        let righe = TestoRiunione.leggi(markdown).righe.filter { $0.chi != nil }
        // Con un conteggio diverso i tempi finirebbero sulla voce di un altro.
        guard righe.count == tempi.count else { return nil }
        return puliti(zip(righe, tempi).map { riga, tempo -> Intervento in
            (numero(di: riga.chi, persone: persone), tempo.inizio, tempo.fine)
        })
    }

    /// Per le riunioni trascritte prima che esistesse `battute.json`: dal solo Markdown, che ha l'inizio di ogni battuta
    /// al secondo. La fine e' l'inizio della battuta dopo, al massimo 20 secondi; i bordi si accorciano perche' incerti.
    public static func tratti(markdown: String, persone: [String: String]) -> [Int: [TrattoVoce]] {
        let righe = TestoRiunione.leggi(markdown).righe.filter { $0.chi != nil }
        return puliti(righe.indices.map { i -> Intervento in
            let inizio = righe[i].tempo
            let dopo = i + 1 < righe.count ? righe[i + 1].tempo : inizio + 10
            return (numero(di: righe[i].chi, persone: persone), inizio + 0.5, max(inizio + 0.5, min(dopo, inizio + 20) - 1))
        })
    }

    /// La battuta piu' lunga di una persona: basta a riconoscerla a colpo d'occhio.
    public static func estratto(markdown: String, numero: Int, persone: [String: String]) -> (testo: String, tempo: TimeInterval, fine: TimeInterval)? {
        let righe = TestoRiunione.leggi(markdown).righe.filter { $0.chi != nil }
        let sue = righe.indices.filter { self.numero(di: righe[$0].chi, persone: persone) == numero }
        // A parita' vince la prima: l'ordine non deve cambiare tra una lettura e l'altra.
        guard let i = sue.max(by: { (righe[$0].testo.count, -$0) < (righe[$1].testo.count, -$1) }) else { return nil }
        let dopo = i + 1 < righe.count ? righe[i + 1].tempo : righe[i].tempo + 15
        return (righe[i].testo, righe[i].tempo, max(righe[i].tempo + 2, min(dopo, righe[i].tempo + 15)))
    }

    private static func numero(di chi: String?, persone: [String: String]) -> Int? {
        if let generico = chi.flatMap(numeroGenerico) { return generico }
        // Un nome dato a due persone non dice di chi e' la voce.
        let chiavi = persone.filter { $0.value == chi }.map(\.key)
        return chiavi.count == 1 ? Int(chiavi[0]) : nil
    }

    /// Le voci con un nome nelle altre riunioni.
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

    /// Le proposte per le persone ancora senza nome di una riunione.
    public static func proposte(riunione: Riunione, voci: VociRiunione, note: [VoceNota]) -> [PropostaVoce] {
        let presi = Set((riunione.persone ?? [:]).values.compactMap { nomeVero($0)?.lowercased() })
        let nomi = Set(note.map(\.nome)).sorted()
        // Per nome: la stessa voce nota non si propone a due persone.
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

    /// Chi parla in un intervallo; `persona` nil per chi non ha impronta ma copre comunque la voce degli altri.
    private typealias Intervento = (persona: Int?, inizio: TimeInterval, fine: TimeInterval)

    /// Toglie le sovrapposizioni con gli altri, gli spezzoni sotto 1 s e le persone con troppo poca voce.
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

    /// N di «Persona N» o «Person N»: un'etichetta, non un nome.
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

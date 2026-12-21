import AVFoundation

/// Come riascoltare insieme le due tracce di una riunione: la tua voce (microfono) e quella degli altri (sistema).
/// Senza cuffie il microfono risente gli altri dalle casse: mescolato cosi' com'e' fa eco. E le due tracce hanno
/// volumi diversi. Qui si decide, dall'audio stesso, quando il microfono va aperto e quanto alzare ciascuna.
public enum MiscelaRiunione {
    /// Secondi per finestra di misura.
    public static let passo: TimeInterval = 0.05

    public struct Esito: Equatable, Sendable {
        /// Per quanto moltiplicare le tracce perche' le due voci suonino alla pari.
        public let guadagnoMicrofono: Float
        public let guadagnoSistema: Float
        /// Per ogni finestra: stai parlando tu (e non e' il ritorno degli altri).
        public let microfonoAperto: [Bool]
        /// Per ogni finestra: gli altri stanno parlando.
        public let sistemaAttivo: [Bool]
    }

    /// Il volume a cui si portano le voci, e di quanto al massimo si alza una traccia registrata bassa.
    static let livello: Float = 0.08
    static let guadagnoMassimo: Float = 16
    /// Di quanto la tua voce deve superare il ritorno degli altri per aprire il microfono mentre parlano.
    static let fattore: Float = 1.5

    /// `microfono` e `sistema`: volume medio (RMS) per finestra, dal secondo zero. Una traccia che manca e' vuota.
    public static func calcola(microfono: [Float], sistema: [Float]) -> Esito {
        let n = max(microfono.count, sistema.count)
        let mic = microfono + [Float](repeating: 0, count: n - microfono.count)
        let sis = sistema + [Float](repeating: 0, count: n - sistema.count)
        let sogliaMic = soglia(mic), sogliaSis = soglia(sis)
        let sistemaAttivo = sis.map { $0 > sogliaSis }
        // Il ritorno arriva con un po' di ritardo e di coda: si confronta con il massimo degli altri negli ultimi 0,3 s.
        let vicino = (0..<n).map { i in sis[max(0, i - 6)...i].max() ?? 0 }
        let attivoVicino = (0..<n).map { i in sistemaAttivo[max(0, i - 6)...i].contains(true) }

        // Quanto degli altri rientra nel microfono: il rapporto nei momenti in cui rientra di piu'.
        let rapporti = (0..<n).compactMap { sistemaAttivo[$0] ? mic[$0] / vicino[$0] : nil }.sorted()
        let rientro = rapporti.count >= 20 ? rapporti[rapporti.count * 9 / 10] : 0

        var grezzo = (0..<n).map { i in mic[i] > sogliaMic && (!attivoVicino[i] || mic[i] > rientro * vicino[i] * fattore) }
        // Mentre parlano gli altri un guizzo isolato e' ancora ritorno: la tua voce dura almeno 0,2 s.
        var i = 0
        while i < n {
            guard grezzo[i] else { i += 1; continue }
            var fine = i
            while fine < n, grezzo[fine] { fine += 1 }
            if fine - i < 4, attivoVicino[i..<fine].contains(true) { for k in i..<fine { grezzo[k] = false } }
            i = fine
        }
        // Una voce non si apre e chiude a ogni sillaba: si anticipa di poco e si tiene per le pause brevi.
        var aperto = grezzo
        for i in 0..<n where !grezzo[i] {
            let dopo = grezzo[min(n - 1, i + 1)...min(n - 1, i + 2)].contains(true)
            let prima = grezzo[max(0, i - 5)...max(0, i - 1)].contains(true)
            if dopo || prima { aperto[i] = true }
        }

        let livelloMic = mediana((0..<n).compactMap { grezzo[$0] ? mic[$0] : nil })
        let livelloSis = mediana((0..<n).compactMap { sistemaAttivo[$0] ? sis[$0] : nil })
        func guadagno(_ voce: Float) -> Float { voce > 0 ? min(guadagnoMassimo, max(0.25, livello / voce)) : 1 }
        return Esito(guadagnoMicrofono: guadagno(livelloMic), guadagnoSistema: guadagno(livelloSis),
                     microfonoAperto: aperto, sistemaAttivo: sistemaAttivo)
    }

    /// Scrive in `uscita` (WAV) le due tracce mescolate: voci alla pari, microfono aperto solo quando parli tu.
    /// Un file solo resta in sincrono a qualunque velocita'.
    public static func mescola(microfono: URL, sistema: URL, esito: Esito, in uscita: URL) throws {
        let mic = try AVAudioFile(forReading: microfono), sis = try AVAudioFile(forReading: sistema)
        let formato = sis.processingFormat
        guard mic.processingFormat.sampleRate == formato.sampleRate else { throw ErroreAudio.conversioneNonRiuscita }
        let scrittore = try AVAudioFile(forWriting: uscita, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: formato.sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let perFinestra = max(1, Int((formato.sampleRate * passo).rounded()))
        let capienza = AVAudioFrameCount(perFinestra * 400)
        guard let a = AVAudioPCMBuffer(pcmFormat: mic.processingFormat, frameCapacity: capienza),
              let b = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: capienza),
              let fuori = AVAudioPCMBuffer(pcmFormat: scrittore.processingFormat, frameCapacity: capienza) else { throw ErroreAudio.conversioneNonRiuscita }
        let totale = max(mic.length, sis.length)
        var fatti: AVAudioFramePosition = 0
        // Il guadagno del microfono si muove piano (circa 30 ms) per non fare clic.
        var corrente: Float = 0
        let scatto = Float(1 / (formato.sampleRate * 0.03))
        while fatti < totale {
            a.frameLength = 0; b.frameLength = 0
            if mic.framePosition < mic.length { try mic.read(into: a, frameCount: capienza) }
            if sis.framePosition < sis.length { try sis.read(into: b, frameCount: capienza) }
            let quanti = Int(max(a.frameLength, b.frameLength))
            guard quanti > 0, let x = a.floatChannelData?[0], let y = b.floatChannelData?[0], let z = fuori.floatChannelData?[0] else { break }
            for k in 0..<quanti {
                let finestra = (Int(fatti) + k) / perFinestra
                let meta: Float = finestra < esito.microfonoAperto.count && esito.microfonoAperto[finestra] ? esito.guadagnoMicrofono : 0
                corrente += max(-scatto * esito.guadagnoMicrofono, min(scatto * esito.guadagnoMicrofono, meta - corrente))
                let somma = (k < Int(a.frameLength) ? x[k] * corrente : 0) + (k < Int(b.frameLength) ? y[k] * esito.guadagnoSistema : 0)
                // Sopra 0,8 si curva invece di tagliare.
                let forte = abs(somma)
                z[k] = forte <= 0.8 ? somma : (somma < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((forte - 0.8) / 0.2))
            }
            fuori.frameLength = AVAudioFrameCount(quanti)
            try scrittore.write(from: fuori)
            fatti += AVAudioFramePosition(quanti)
        }
    }

    /// Sopra il rumore di fondo: tre volte il livello delle finestre piu' quiete.
    private static func soglia(_ valori: [Float]) -> Float {
        guard !valori.isEmpty else { return .infinity }
        let ordinati = valori.sorted()
        return max(ordinati[ordinati.count / 5] * 3, (ordinati.last ?? 0) * 0.02, 1e-4)
    }

    private static func mediana(_ valori: [Float]) -> Float {
        guard !valori.isEmpty else { return 0 }
        return valori.sorted()[valori.count / 2]
    }

    /// Il volume medio di un file audio, una misura per finestra.
    public static func volumi(di url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let formato = file.processingFormat
        let perFinestra = AVAudioFrameCount(max(1, (formato.sampleRate * passo).rounded()))
        guard let pezzo = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: perFinestra * 200) else { return [] }
        var volumi: [Float] = []
        volumi.reserveCapacity(Int(file.length) / Int(perFinestra) + 1)
        while file.framePosition < file.length {
            try file.read(into: pezzo)
            guard pezzo.frameLength > 0, let canale = pezzo.floatChannelData?[0] else { break }
            var i = 0
            while i < Int(pezzo.frameLength) {
                let fine = min(Int(pezzo.frameLength), i + Int(perFinestra))
                var somma: Float = 0
                for k in i..<fine { somma += canale[k] * canale[k] }
                volumi.append((somma / Float(fine - i)).squareRoot())
                i = fine
            }
        }
        return volumi
    }
}

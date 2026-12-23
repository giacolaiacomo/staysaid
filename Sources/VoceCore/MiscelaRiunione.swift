import AVFoundation

/// How to play back a meeting's two tracks together: your voice (microphone) and the others' (system).
/// Without headphones the microphone picks up the others from the speakers: mixed as is, it echoes. And the two tracks
/// have different volumes. Here we decide, from the audio itself, when to open the microphone and how much to boost each.
public enum MiscelaRiunione {
    /// Seconds per measurement window.
    public static let passo: TimeInterval = 0.05

    public struct Esito: Equatable, Sendable {
        /// How much to multiply the tracks so the two voices sound even.
        public let guadagnoMicrofono: Float
        public let guadagnoSistema: Float
        /// For each window: you're speaking (and it isn't the others' bleed).
        public let microfonoAperto: [Bool]
        /// For each window: the others are speaking.
        public let sistemaAttivo: [Bool]
    }

    /// The level voices are brought to, and the most a quietly recorded track gets boosted.
    static let livello: Float = 0.08
    static let guadagnoMassimo: Float = 16
    /// How much your voice must exceed the others' bleed to open the microphone while they speak.
    static let fattore: Float = 1.5

    /// `microfono` and `sistema`: mean volume (RMS) per window, from second zero. A missing track is empty.
    public static func calcola(microfono: [Float], sistema: [Float]) -> Esito {
        let n = max(microfono.count, sistema.count)
        let mic = microfono + [Float](repeating: 0, count: n - microfono.count)
        let sis = sistema + [Float](repeating: 0, count: n - sistema.count)
        let sogliaMic = soglia(mic), sogliaSis = soglia(sis)
        let sistemaAttivo = sis.map { $0 > sogliaSis }
        // The bleed arrives with a bit of delay and tail: compare with the others' maximum over the last 0.3 s.
        let vicino = (0..<n).map { i in sis[max(0, i - 6)...i].max() ?? 0 }
        let attivoVicino = (0..<n).map { i in sistemaAttivo[max(0, i - 6)...i].contains(true) }

        // How much of the others leaks into the microphone: the ratio at the moments where it leaks the most.
        let rapporti = (0..<n).compactMap { sistemaAttivo[$0] ? mic[$0] / vicino[$0] : nil }.sorted()
        let rientro = rapporti.count >= 20 ? rapporti[rapporti.count * 9 / 10] : 0

        var grezzo = (0..<n).map { i in mic[i] > sogliaMic && (!attivoVicino[i] || mic[i] > rientro * vicino[i] * fattore) }
        // While the others speak an isolated spike is still bleed: your voice lasts at least 0.2 s.
        var i = 0
        while i < n {
            guard grezzo[i] else { i += 1; continue }
            var fine = i
            while fine < n, grezzo[fine] { fine += 1 }
            if fine - i < 4, attivoVicino[i..<fine].contains(true) { for k in i..<fine { grezzo[k] = false } }
            i = fine
        }
        // A voice doesn't open and close on every syllable: open a bit early and hold through short pauses.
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

    /// Writes to `uscita` (WAV) the two tracks mixed: voices even, microphone open only when you speak.
    /// A single file stays in sync at any speed.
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
        // The microphone gain moves slowly (about 30 ms) to avoid clicks.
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
                // Above 0.8 bend the curve instead of clipping.
                let forte = abs(somma)
                z[k] = forte <= 0.8 ? somma : (somma < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((forte - 0.8) / 0.2))
            }
            fuori.frameLength = AVAudioFrameCount(quanti)
            try scrittore.write(from: fuori)
            fatti += AVAudioFramePosition(quanti)
        }
    }

    /// Above the background noise: three times the level of the quietest windows.
    private static func soglia(_ valori: [Float]) -> Float {
        guard !valori.isEmpty else { return .infinity }
        let ordinati = valori.sorted()
        return max(ordinati[ordinati.count / 5] * 3, (ordinati.last ?? 0) * 0.02, 1e-4)
    }

    private static func mediana(_ valori: [Float]) -> Float {
        guard !valori.isEmpty else { return 0 }
        return valori.sorted()[valori.count / 2]
    }

    /// The mean volume of an audio file, one measurement per window.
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

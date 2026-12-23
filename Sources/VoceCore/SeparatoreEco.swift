import Accelerate
import Foundation
import Synchronization

/// The person recording uses speakers, so their microphone hears the others too. With the system track
/// as reference: align (GCC-PHAT), estimate the echo per band with least squares, and keep the
/// echo-free microphone only where the residual exceeds the estimated echo.
public struct SeparatoreEco: SeparatoreVoce {
    public init() {}

    public func separa(microfono: URL, sistema: URL, uscita: URL) async throws {
        try Task.checkCancellation()
        let annullamento = AnnullamentoEco()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (fine: CheckedContinuation<Void, any Error>) in
                // GCD queue: the computation takes seconds and must not occupy the concurrency threads.
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try SeparazioneEco(annullamento: annullamento).esegui(microfono: microfono, sistema: sistema, uscita: uscita)
                        fine.resume()
                    } catch {
                        fine.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            annullamento.annulla()
        }
    }
}

// MARK: - Parameters

private enum ParametriEco {
    static let frequenza = 16_000
    static let lunghezzaFrame = 512
    static let passoFrame = 256
    static let bande = lunghezzaFrame / 2 + 1
    /// Past reference frames in each band's filter.
    static let coefficienti = 20
    /// Least-squares block (20 s) and context per side (10 s), in frames.
    static let bloccoFrame = 20 * frequenza / passoFrame
    static let contornoFrame = bloccoFrame / 2

    static let finestraRitardo = 6 * frequenza
    static let passoRitardo = 2 * frequenza
    static let ricercaRitardo = frequenza / 2
    static let sogliaPicco = 12.0
    /// The reference arrives 30 ms before the expected echo.
    static let anticipo = 480

    /// About 190-3,700 Hz.
    static let bandeVoce = 6..<120
    static let mediaFrame = 12
    static let soglia: Float = 1
    static let sopraRumore: Float = 8
    /// Voice-band energy of white noise at -65 dBFS: below it, the microphone never opens.
    static let energiaMinima = Float(bandeVoce.count * passoFrame) * 3.16e-7
    static let chiusura = 25
    static let apertura = 12
    static let dilatazione = 19
    static let rampa = 3

    /// Periodic root-Hann. Halved for analysis, because the vDSP FFT doubles: spectra
    /// come back to numpy's scale. Divided by the length for synthesis, since the inverse FFT multiplies by it.
    static let finestraAnalisi: [Float] = radiceHann.map { $0 * 0.5 }
    static let finestraSintesi: [Float] = radiceHann.map { $0 / Float(lunghezzaFrame) }
    private static var radiceHann: [Float] {
        (0..<lunghezzaFrame).map { Float((0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(lunghezzaFrame))).squareRoot()) }
    }
}

// MARK: - Cancellation

private final class AnnullamentoEco: Sendable {
    private let annullato = Atomic<Bool>(false)
    func annulla() { annullato.store(true, ordering: .relaxed) }
    func verifica() throws { if annullato.load(ordering: .relaxed) { throw CancellationError() } }
}

// MARK: - Separation

private struct EnergieEco {
    var residuo: [Float]
    var eco: [Float]
    var microfono: [Float]
}

/// Delay of the microphone relative to the system, piecewise constant: `valori[i]` applies from `inizi[i]` to the next segment.
private struct RitardiEco {
    var inizi: [Int]
    var valori: [Int]

    static var nessuno: RitardiEco { RitardiEco(inizi: [0], valori: [0]) }

    func indice(di t: Int) -> Int {
        var basso = 0, alto = inizi.count - 1
        while basso < alto {
            let medio = (basso + alto + 1) / 2
            if inizi[medio] <= t { basso = medio } else { alto = medio - 1 }
        }
        return basso
    }
}

private final class SeparazioneEco {
    private typealias P = ParametriEco
    private let annullamento: AnnullamentoEco

    init(annullamento: AnnullamentoEco) { self.annullamento = annullamento }

    func esegui(microfono: URL, sistema: URL, uscita: URL) throws {
        let mic: LettoreTracciaEco
        do { mic = try LettoreTracciaEco(url: microfono) } catch { throw ErroreAudio.illeggibile }
        // System track missing or unreadable: no echo to remove.
        let sis = try? LettoreTracciaEco(url: sistema)
        let n = mic.campioni

        let cartella = uscita.deletingLastPathComponent()
        let id = UUID().uuidString
        let parziale = cartella.appendingPathComponent(".\(uscita.lastPathComponent).\(id).parziale")
        let lineare = cartella.appendingPathComponent(".\(uscita.lastPathComponent).\(id).lineare")
        defer {
            try? FileManager.default.removeItem(at: lineare)
            try? FileManager.default.removeItem(at: parziale)
        }

        if n > 0 {
            let ritardi = try stimaRitardi(mic: mic, sis: sis, n: n)
            let energie = try togliEco(mic: mic, sis: sis, n: n, ritardi: ritardi, in: lineare)
            let guadagni = voceDiChiRegistra(energie)
            try applica(guadagni, da: lineare, campioni: n, in: parziale)
        } else {
            try ScrittoreWAV(url: parziale).chiudi()
        }
        try annullamento.verifica()
        guard rename(parziale.path, uscita.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: uscita.path])
        }
    }

    // MARK: Delay

    /// GCC-PHAT on 6 s windows every 2 s; keep the sharp peaks, median over 5, and each instant
    /// takes the nearest window.
    private func stimaRitardi(mic: LettoreTracciaEco, sis: LettoreTracciaEco?, n: Int) throws -> RitardiEco {
        let finestra = P.finestraRitardo, ricerca = P.ricercaRitardo
        guard let sis, sis.campioni > 0, n > finestra else { return .nessuno }
        var log2n = 0
        while 1 << log2n < finestra + ricerca { log2n += 1 }
        let fft = FFTEco(log2n: log2n)
        let lunghezza = 1 << log2n, meta = lunghezza / 2
        let bm = memoriaEco(lunghezza), bs = memoriaEco(lunghezza)
        let ar = memoriaEco(meta), ai = memoriaEco(meta), br = memoriaEco(meta), bi = memoriaEco(meta)
        defer { for p in [bm, bs, ar, ai, br, bi] { p.deallocate() } }
        // The vDSP FFT doubles: the term that avoids division by zero must be scaled like |A·B̄|.
        let piccolo: Float = 4e-6

        var centri: [Int] = [], valori: [Int] = []
        var k = 0
        while k < n - finestra {
            try annullamento.verifica()
            try mic.leggi(da: k, quanti: finestra, in: bm, limite: n)
            try sis.leggi(da: k, quanti: finestra, in: bs, limite: n)
            (bm + finestra).update(repeating: 0, count: lunghezza - finestra)
            (bs + finestra).update(repeating: 0, count: lunghezza - finestra)
            fft.avanti(bm, re: ar, im: ai)
            fft.avanti(bs, re: br, im: bi)
            // A·B̄ / |A·B̄|; position 0 holds DC (re) and Nyquist (im), both real.
            let c0 = ar[0] * br[0], cn = ai[0] * bi[0]
            ar[0] = c0 / (abs(c0) + piccolo)
            ai[0] = cn / (abs(cn) + piccolo)
            for q in 1..<meta {
                let cr = ar[q] * br[q] + ai[q] * bi[q]
                let ci = ai[q] * br[q] - ar[q] * bi[q]
                let modulo = (cr * cr + ci * ci).squareRoot() + piccolo
                ar[q] = cr / modulo
                ai[q] = ci / modulo
            }
            fft.indietro(re: ar, im: ai, in: bm)
            if let ritardo = piccoCorrelazione(bm, lunghezza: lunghezza, ricerca: ricerca) {
                centri.append(k + finestra / 2)
                valori.append(ritardo)
            }
            k += P.passoRitardo
        }
        guard !valori.isEmpty else { return .nessuno }

        // Median over 5, with the window shortened at the edges.
        let mediane = valori.indices.map { i -> Int in
            let vicini = valori[max(0, i - 2)...min(valori.count - 1, i + 2)].sorted()
            return vicini[vicini.count / 2]
        }
        var inizi = [0]
        for i in 1..<centri.count { inizi.append((centri[i - 1] + centri[i]) / 2 + 1) }
        return RitardiEco(inizi: inizi, valori: mediane)
    }

    /// Delay in samples of the peak within ±`ricerca`, if it exceeds 12 deviations.
    private func piccoCorrelazione(_ r: UnsafePointer<Float>, lunghezza: Int, ricerca: Int) -> Int? {
        var somma = 0.0, quadrati = 0.0, massimo = -Double.infinity, indice = 0
        for i in 0..<(2 * ricerca) {
            let v = Double(i < ricerca ? r[lunghezza - ricerca + i] : r[i - ricerca])
            somma += v
            quadrati += v * v
            if v > massimo { massimo = v; indice = i }
        }
        let conteggio = Double(2 * ricerca)
        let media = somma / conteggio
        let deviazione = max(0, quadrati / conteggio - media * media).squareRoot()
        guard deviazione > 0, massimo / deviazione > P.sogliaPicco else { return nil }
        return indice - ricerca
    }

    /// The system track realigned to the microphone and advanced by 30 ms; zero outside the meeting.
    private func leggiRiferimento(sis: LettoreTracciaEco?, ritardi: RitardiEco, n: Int, da inizio: Int, quanti: Int, in uscita: UnsafeMutablePointer<Float>) throws {
        guard let sis else { uscita.update(repeating: 0, count: quanti); return }
        var fatti = 0
        while fatti < quanti {
            let t = inizio + fatti, resto = quanti - fatti
            if t < 0 {
                let z = min(resto, -t)
                (uscita + fatti).update(repeating: 0, count: z)
                fatti += z
                continue
            }
            if t >= n {
                (uscita + fatti).update(repeating: 0, count: resto)
                return
            }
            let i = ritardi.indice(di: t)
            let fineTratto = i + 1 < ritardi.inizi.count ? min(n, ritardi.inizi[i + 1]) : n
            let q = min(resto, fineTratto - t)
            try sis.leggi(da: t - ritardi.valori[i] + P.anticipo, quanti: q, in: uscita + fatti, limite: n)
            fatti += q
        }
    }

    // MARK: Linear echo

    /// Removes the estimated echo in 20 s blocks, writes the cleaned microphone to `url` and returns
    /// the voice-band energies for each frame.
    private func togliEco(mic: LettoreTracciaEco, sis: LettoreTracciaEco?, n: Int, ritardi: RitardiEco, in url: URL) throws -> EnergieEco {
        let N = P.lunghezzaFrame, H = P.passoFrame, F = P.bande, L = P.coefficienti
        let B = P.bloccoFrame, C = P.contornoFrame
        let frame = (n + N) / H + 1
        let capienza = B + 2 * C, capienzaX = capienza + L - 1

        let fft = FFTEco(log2n: 9)
        let campioni = memoriaEco(capienzaX * H + N)
        let mr = memoriaEco(F * capienza), mi = memoriaEco(F * capienza)
        let xr = memoriaEco(F * capienzaX), xi = memoriaEco(F * capienzaX), xn = memoriaEco(F * capienzaX)
        let er = memoriaEco(F * B), ei = memoriaEco(F * B)
        let yr = memoriaEco(B), yi = memoriaEco(B)
        let fr = memoriaEco(N / 2), fi = memoriaEco(N / 2), appoggio = memoriaEco(N), coda = memoriaEco(H)
        defer { for p in [campioni, mr, mi, xr, xi, xn, er, ei, yr, yi, fr, fi, appoggio, coda] { p.deallocate() } }

        let minimiQuadrati = MinimiQuadratiEco(coefficienti: L)
        var energie = EnergieEco(
            residuo: [Float](repeating: 0, count: frame),
            eco: [Float](repeating: 0, count: frame),
            microfono: [Float](repeating: 0, count: frame))
        var pcm: [Int16] = []
        pcm.reserveCapacity(B * H)
        let scrittore = try ScrittoreWAV(url: url)

        func analizza(_ frameDaFare: Int, re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>, passo: Int) {
            P.finestraAnalisi.withUnsafeBufferPointer { finestra in
                for u in 0..<frameDaFare {
                    vDSP_vmul(campioni + u * H, 1, finestra.baseAddress!, 1, appoggio, 1, vDSP_Length(N))
                    fft.avanti(appoggio, re: fr, im: fi)
                    re[u] = fr[0]; im[u] = 0
                    re[(F - 1) * passo + u] = fi[0]; im[(F - 1) * passo + u] = 0
                    for q in 1..<(F - 1) {
                        re[q * passo + u] = fr[q]
                        im[q * passo + u] = fi[q]
                    }
                }
            }
        }

        var k0 = 0
        while k0 < frame {
            try annullamento.verifica()
            let k1 = min(frame, k0 + B)
            let a = max(0, k0 - C), b = min(frame, k1 + C)
            let tb = b - a, c0 = k0 - a, cn = k1 - k0

            // Microphone frames [a, b) and reference frames [a - L + 1, b): frame k covers [kH - N, kH).
            try mic.leggi(da: a * H - N, quanti: (tb - 1) * H + N, in: campioni, limite: n)
            // Where the microphone is zero (muted in the call) there's no echo to learn from.
            let vivi = trattiViviEco(campioni, frame: tb, passo: H, lunghezza: N)
            analizza(tb, re: mr, im: mi, passo: capienza)
            try leggiRiferimento(sis: sis, ritardi: ritardi, n: n, da: (a - L + 1) * H - N, quanti: (tb + L - 2) * H + N, in: campioni)
            analizza(tb + L - 1, re: xr, im: xi, passo: capienzaX)
            vDSP_vneg(xi, 1, xn, 1, vDSP_Length(F * capienzaX))

            for f in 0..<F {
                let pmr = mr + f * capienza, pmi = mi + f * capienza
                let pxr = xr + f * capienzaX, pxi = xi + f * capienzaX
                minimiQuadrati.stima(xr: pxr, xi: pxi, xn: xn + f * capienzaX, mr: pmr, mi: pmi, tratti: vivi)
                yr.update(repeating: 0, count: cn)
                yi.update(repeating: 0, count: cn)
                for j in 0..<L {
                    let hr = minimiQuadrati.hr[j], hi = minimiQuadrati.hi[j]
                    let sr = pxr + c0 + j, si = pxi + c0 + j
                    for u in 0..<cn {
                        yr[u] += hr * sr[u] - hi * si[u]
                        yi[u] += hr * si[u] + hi * sr[u]
                    }
                }
                let per = er + f * B, pei = ei + f * B
                for u in 0..<cn {
                    per[u] = pmr[c0 + u] - yr[u]
                    pei[u] = pmi[c0 + u] - yi[u]
                }
                if P.bandeVoce.contains(f) {
                    for u in 0..<cn {
                        energie.residuo[k0 + u] += per[u] * per[u] + pei[u] * pei[u]
                        energie.eco[k0 + u] += yr[u] * yr[u] + yi[u] * yi[u]
                        energie.microfono[k0 + u] += pmr[c0 + u] * pmr[c0 + u] + pmi[c0 + u] * pmi[c0 + u]
                    }
                }
            }

            // Overlap-add synthesis: after frame k, samples [kH - N, kH - N + H) are final.
            pcm.removeAll(keepingCapacity: true)
            P.finestraSintesi.withUnsafeBufferPointer { finestra in
                for u in 0..<cn {
                    let k = k0 + u
                    fr[0] = er[u]
                    fi[0] = er[(F - 1) * B + u]
                    for q in 1..<(F - 1) {
                        fr[q] = er[q * B + u]
                        fi[q] = ei[q * B + u]
                    }
                    fft.indietro(re: fr, im: fi, in: appoggio)
                    vDSP_vmul(appoggio, 1, finestra.baseAddress!, 1, appoggio, 1, vDSP_Length(N))
                    for q in 0..<H {
                        let v = coda[q] + appoggio[q]
                        coda[q] = appoggio[H + q]
                        let t = k * H + q - N
                        if t >= 0, t < n { pcm.append(quantizzaEco(v)) }
                    }
                }
            }
            try autoreleasepool { try scrittore.scrivi(pcm) }
            k0 = k1
        }
        try scrittore.chiudi()
        return energie
    }

    // MARK: Who is speaking

    /// Gain per frame, 0 to 1: open where the residual exceeds the estimated echo and the background noise.
    private func voceDiChiRegistra(_ energie: EnergieEco) -> [Float] {
        let e = mediaMobileEco(energie.residuo, P.mediaFrame)
        let y = mediaMobileEco(energie.eco, P.mediaFrame)
        let x = mediaMobileEco(energie.microfono, P.mediaFrame)
        // Muted stretches are exact zeros: counting them would drive the background noise to zero.
        let rumore = percentileEco(x.filter { $0 > P.energiaMinima * 1e-4 }, 0.1)
        let minimo = max(P.sopraRumore * rumore, P.energiaMinima)
        var aperto = e.indices.map { e[$0] > P.soglia * y[$0] && e[$0] > minimo }
        aperto = erosioneEco(dilatazioneEco(aperto, P.chiusura), P.chiusura)
        aperto = dilatazioneEco(erosioneEco(aperto, P.apertura), P.apertura)
        aperto = dilatazioneEco(aperto, P.dilatazione)
        return mediaMobileEco(aperto.map { $0 ? 1 : 0 }, P.rampa)
    }

    /// Cleaned microphone times the gain, interpolated between frame centers.
    private func applica(_ guadagni: [Float], da lineare: URL, campioni n: Int, in url: URL) throws {
        let H = P.passoFrame
        let lettore = try LettoreTracciaEco(url: lineare)
        let scrittore = try ScrittoreWAV(url: url)
        let passo = 4 * P.frequenza
        let buffer = memoriaEco(passo)
        defer { buffer.deallocate() }
        var pcm = [Int16](repeating: 0, count: passo)
        var t0 = 0
        while t0 < n {
            try annullamento.verifica()
            let q = min(passo, n - t0)
            try lettore.leggi(da: t0, quanti: q, in: buffer, limite: n)
            for i in 0..<q {
                // Frame k is centered on sample H(k - 1).
                let t = t0 + i
                let k = (t + H) / H
                let frazione = Float((t + H) % H) / Float(H)
                let g = guadagni[k] * (1 - frazione) + guadagni[min(k + 1, guadagni.count - 1)] * frazione
                pcm[i] = quantizzaEco(buffer[i] * g)
            }
            try autoreleasepool {
                try pcm.withUnsafeBufferPointer { try scrittore.scrivi(UnsafeBufferPointer(rebasing: $0[..<q])) }
            }
            t0 += q
        }
        try scrittore.chiudi()
    }
}

// MARK: - Least squares per band

/// Complex filter mapping the reference onto the microphone in one band. `x` has `frame + coefficienti - 1`
/// values: microphone frame t uses x[t ..< t + coefficienti].
private final class MinimiQuadratiEco {
    let coefficienti: Int
    private(set) var hr: [Float]
    private(set) var hi: [Float]
    private var gr: [Double], gi: [Double], br: [Double], bi: [Double]
    /// Products of the current segment, before adding them to `gr` and `gi`.
    private var pr: [Double], pi: [Double]
    private let prodotto = memoriaEco(2)

    init(coefficienti: Int) {
        self.coefficienti = coefficienti
        hr = [Float](repeating: 0, count: coefficienti)
        hi = hr
        gr = [Double](repeating: 0, count: coefficienti * coefficienti)
        gi = gr
        pr = gr
        pi = gr
        br = [Double](repeating: 0, count: coefficienti)
        bi = br
    }

    deinit { prodotto.deallocate() }

    /// `xn` is the imaginary part of `x` with its sign flipped. Only the frames in `tratti` count.
    func stima(xr: UnsafeMutablePointer<Float>, xi: UnsafeMutablePointer<Float>, xn: UnsafeMutablePointer<Float>,
               mr: UnsafeMutablePointer<Float>, mi: UnsafeMutablePointer<Float>, tratti: [Range<Int>]) {
        let L = coefficienti
        for k in gr.indices { gr[k] = 0; gi[k] = 0 }
        for d in 0..<L { br[d] = 0; bi[d] = 0 }
        for tratto in tratti {
            let t0 = tratto.lowerBound, t1 = tratto.upperBound, tb = tratto.count
            for d in 0..<L {
                // G[0][d] = Σ conj(x[t]) x[t+d]; b[d] = Σ conj(x[t+d]) m[t]
                (pr[d], pi[d]) = puntoEco(xr + t0, xn + t0, xr + t0 + d, xi + t0 + d, tb)
                let (sr, si) = puntoEco(xr + t0 + d, xn + t0 + d, mr + t0, mi + t0, tb)
                br[d] += sr
                bi[d] += si
                gr[d] += pr[d]
                gi[d] += pi[d]
            }
            // Each row of G comes from the previous one: drop the first product and add the one after the last.
            for i in 1..<L {
                let ar0 = Double(xr[t0 + i - 1]), ai0 = Double(xi[t0 + i - 1])
                let ar1 = Double(xr[t1 + i - 1]), ai1 = Double(xi[t1 + i - 1])
                for j in i..<L {
                    let cr0 = Double(xr[t0 + j - 1]), ci0 = Double(xi[t0 + j - 1])
                    let cr1 = Double(xr[t1 + j - 1]), ci1 = Double(xi[t1 + j - 1])
                    let k = i * L + j, sopra = (i - 1) * L + j - 1
                    pr[k] = pr[sopra] - (ar0 * cr0 + ai0 * ci0) + (ar1 * cr1 + ai1 * ci1)
                    pi[k] = pi[sopra] - (ar0 * ci0 - ai0 * cr0) + (ar1 * ci1 - ai1 * cr1)
                    gr[k] += pr[k]
                    gi[k] += pi[k]
                }
            }
        }
        var traccia = 0.0
        for i in 0..<L {
            gi[i * L + i] = 0
            traccia += gr[i * L + i]
            for j in 0..<i {
                gr[i * L + j] = gr[j * L + i]
                gi[i * L + j] = -gi[j * L + i]
            }
        }
        let regolarizzazione = traccia / Double(L) * 1e-3 + 1e-6
        for i in 0..<L { gr[i * L + i] += regolarizzazione }
        guard cholesky() else {
            for j in 0..<L { hr[j] = 0; hi[j] = 0 }
            return
        }
        // L w = b, then Lᴴ h = w; w stays in b.
        for i in 0..<L {
            var sr = br[i], si = bi[i]
            for k in 0..<i {
                let lr = gr[i * L + k], li = gi[i * L + k]
                sr -= lr * br[k] - li * bi[k]
                si -= lr * bi[k] + li * br[k]
            }
            br[i] = sr / gr[i * L + i]
            bi[i] = si / gr[i * L + i]
        }
        for i in stride(from: L - 1, through: 0, by: -1) {
            var sr = br[i], si = bi[i]
            for k in (i + 1)..<L {
                let lr = gr[k * L + i], li = gi[k * L + i]
                sr -= lr * br[k] + li * bi[k]
                si -= lr * bi[k] - li * br[k]
            }
            br[i] = sr / gr[i * L + i]
            bi[i] = si / gr[i * L + i]
            hr[i] = Float(br[i])
            hi[i] = Float(bi[i])
        }
    }

    /// In-place Cholesky on the lower triangle of G. False if G isn't positive definite.
    private func cholesky() -> Bool {
        let L = coefficienti
        for j in 0..<L {
            var d = gr[j * L + j]
            for k in 0..<j { d -= gr[j * L + k] * gr[j * L + k] + gi[j * L + k] * gi[j * L + k] }
            guard d > 0, d.isFinite else { return false }
            let ljj = d.squareRoot()
            gr[j * L + j] = ljj
            gi[j * L + j] = 0
            for i in (j + 1)..<L {
                var sr = gr[i * L + j], si = gi[i * L + j]
                for k in 0..<j {
                    // l[i][k] · conj(l[j][k])
                    let ar = gr[i * L + k], ai = gi[i * L + k], cr = gr[j * L + k], ci = gi[j * L + k]
                    sr -= ar * cr + ai * ci
                    si -= ai * cr - ar * ci
                }
                gr[i * L + j] = sr / ljj
                gi[i * L + j] = si / ljj
            }
        }
        return true
    }

    /// Σ a·b over `n` complex values.
    private func puntoEco(_ ar: UnsafeMutablePointer<Float>, _ ai: UnsafeMutablePointer<Float>,
                          _ br: UnsafeMutablePointer<Float>, _ bi: UnsafeMutablePointer<Float>, _ n: Int) -> (Double, Double) {
        var a = DSPSplitComplex(realp: ar, imagp: ai)
        var b = DSPSplitComplex(realp: br, imagp: bi)
        var c = DSPSplitComplex(realp: prodotto, imagp: prodotto + 1)
        vDSP_zdotpr(&a, 1, &b, 1, &c, vDSP_Length(n))
        return (Double(prodotto[0]), Double(prodotto[1]))
    }
}

// MARK: - Real FFT

/// vDSP real FFT. The spectrum is packed: position 0 holds DC (re) and Nyquist (im).
/// The forward pass doubles relative to the DFT; the inverse multiplies by the length.
private final class FFTEco {
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let meta: Int

    init(log2n: Int) {
        self.log2n = vDSP_Length(log2n)
        meta = (1 << log2n) / 2
        setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2))!
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func avanti(_ segnale: UnsafePointer<Float>, re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>) {
        var spettro = DSPSplitComplex(realp: re, imagp: im)
        segnale.withMemoryRebound(to: DSPComplex.self, capacity: meta) {
            vDSP_ctoz($0, 2, &spettro, 1, vDSP_Length(meta))
        }
        vDSP_fft_zrip(setup, &spettro, 1, log2n, FFTDirection(kFFTDirection_Forward))
    }

    /// Destroys `re` and `im`.
    func indietro(re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>, in segnale: UnsafeMutablePointer<Float>) {
        var spettro = DSPSplitComplex(realp: re, imagp: im)
        vDSP_fft_zrip(setup, &spettro, 1, log2n, FFTDirection(kFFTDirection_Inverse))
        segnale.withMemoryRebound(to: DSPComplex.self, capacity: meta) {
            vDSP_ztoc(&spettro, 1, $0, 2, vDSP_Length(meta))
        }
    }
}

// MARK: - Chunked reading

/// 16 kHz WAV, 16-bit PCM or 32-bit float; keeps only the first channel. If the header length
/// is zero or past the end (file left open), the file's length applies.
private final class LettoreTracciaEco {
    let campioni: Int
    private let handle: FileHandle
    private let inizioDati: UInt64
    private let bytePerFrame: Int
    private let virgolaMobile: Bool

    init(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        self.handle = handle
        let dimensione = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        guard let testa = try handle.read(upToCount: 12).map({ [UInt8]($0) }), testa.count == 12,
              testa[0..<4].elementsEqual("RIFF".utf8), testa[8..<12].elementsEqual("WAVE".utf8) else {
            throw ErroreAudio.illeggibile
        }
        var posizione: UInt64 = 12
        var formato: (virgola: Bool, canali: Int, bit: Int)?
        while posizione + 8 <= dimensione {
            try handle.seek(toOffset: posizione)
            guard let pezzo = try handle.read(upToCount: 8).map({ [UInt8]($0) }), pezzo.count == 8 else { break }
            let taglia = UInt64(Self.le32(pezzo, 4))
            if pezzo[0..<4].elementsEqual("fmt ".utf8) {
                guard let f = try handle.read(upToCount: Int(min(taglia, 40))).map({ [UInt8]($0) }), f.count >= 16 else {
                    throw ErroreAudio.illeggibile
                }
                var codice = Int(Self.le16(f, 0))
                if codice == 0xFFFE, f.count >= 26 { codice = Int(Self.le16(f, 24)) }
                let canali = Int(Self.le16(f, 2)), frequenza = Int(Self.le32(f, 4)), bit = Int(Self.le16(f, 14))
                guard frequenza == ParametriEco.frequenza, canali >= 1,
                      (codice == 1 && bit == 16) || (codice == 3 && bit == 32) else {
                    throw ErroreAudio.illeggibile
                }
                formato = (codice == 3, canali, bit)
            } else if pezzo[0..<4].elementsEqual("data".utf8) {
                guard let formato else { throw ErroreAudio.illeggibile }
                let inizio = posizione + 8
                var byte = taglia
                if byte == 0 || inizio + byte > dimensione { byte = dimensione - inizio }
                inizioDati = inizio
                virgolaMobile = formato.virgola
                bytePerFrame = formato.canali * formato.bit / 8
                campioni = Int(byte) / bytePerFrame
                return
            }
            posizione += 8 + taglia + (taglia & 1)
        }
        throw ErroreAudio.illeggibile
    }

    deinit { try? handle.close() }

    /// Writes `quanti` samples starting at `inizio`; zero before the start and from `limite` or the end of the file on.
    func leggi(da inizio: Int, quanti: Int, in uscita: UnsafeMutablePointer<Float>, limite: Int) throws {
        uscita.update(repeating: 0, count: quanti)
        let primo = max(inizio, 0), fine = min(inizio + quanti, min(campioni, limite))
        guard primo < fine else { return }
        // FileHandle leaves the data read in the autorelease pool: on a GCD queue it would stay until the end.
        try autoreleasepool {
            try handle.seek(toOffset: inizioDati + UInt64(primo * bytePerFrame))
            guard let dati = try handle.read(upToCount: (fine - primo) * bytePerFrame) else { return }
            decodifica(dati, in: uscita + (primo - inizio))
        }
    }

    private func decodifica(_ dati: Data, in destinazione: UnsafeMutablePointer<Float>) {
        let passo = bytePerFrame
        dati.withUnsafeBytes { grezzi in
            let disponibili = grezzi.count / passo
            if virgolaMobile {
                for i in 0..<disponibili {
                    let v = Float(bitPattern: UInt32(littleEndian: grezzi.loadUnaligned(fromByteOffset: i * passo, as: UInt32.self)))
                    destinazione[i] = v.isFinite ? v : 0
                }
            } else {
                for i in 0..<disponibili {
                    destinazione[i] = Float(Int16(littleEndian: grezzi.loadUnaligned(fromByteOffset: i * passo, as: Int16.self))) / 32768
                }
            }
        }
    }

    private static func le16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}

// MARK: - Helpers

private func memoriaEco(_ quanti: Int) -> UnsafeMutablePointer<Float> {
    let p = UnsafeMutablePointer<Float>.allocate(capacity: quanti)
    p.initialize(repeating: 0, count: quanti)
    return p
}

private func quantizzaEco(_ v: Float) -> Int16 {
    guard v.isFinite else { return 0 }
    return Int16(min(max((v * 32768).rounded(), -32768), 32767))
}

/// Centered moving average with reflected edges, like `uniform_filter1d`.
private func mediaMobileEco(_ v: [Float], _ larghezza: Int) -> [Float] {
    let n = v.count
    guard n > 0 else { return [] }
    let sinistra = larghezza / 2
    func riflesso(_ i: Int) -> Int {
        var i = i
        while i < 0 || i >= n { i = i < 0 ? -i - 1 : 2 * n - i - 1 }
        return i
    }
    var uscita = [Float](repeating: 0, count: n)
    for i in 0..<n {
        var somma: Float = 0
        for j in 0..<larghezza { somma += v[riflesso(i - sinistra + j)] }
        uscita[i] = somma / Float(larghezza)
    }
    return uscita
}

/// Frame stretches where the microphone isn't zero: a frame counts if both of its halves are live.
private func trattiViviEco(_ campioni: UnsafePointer<Float>, frame: Int, passo: Int, lunghezza: Int) -> [Range<Int>] {
    let pezzi = frame + lunghezza / passo - 1
    let vivo = (0..<pezzi).map { p -> Bool in
        var massimo: Float = 0
        vDSP_maxmgv(campioni + p * passo, 1, &massimo, vDSP_Length(passo))
        return massimo > 0
    }
    var tratti: [Range<Int>] = []
    var inizio: Int?
    for u in 0...frame {
        let si = u < frame && vivo[u..<(u + lunghezza / passo)].allSatisfy { $0 }
        if si { if inizio == nil { inizio = u } } else if let i = inizio { tratti.append(i..<u); inizio = nil }
    }
    return tratti
}

/// Percentile with linear interpolation, like `numpy.percentile`.
private func percentileEco(_ v: [Float], _ quota: Double) -> Float {
    guard !v.isEmpty else { return 0 }
    let ordinati = v.sorted()
    let posizione = quota * Double(ordinati.count - 1)
    let basso = Int(posizione), alto = min(basso + 1, ordinati.count - 1)
    let frazione = Float(posizione - Double(basso))
    return ordinati[basso] + (ordinati[alto] - ordinati[basso]) * frazione
}

/// Count of open frames in the window [i - prima, i + dopo], clipped at the edges.
private func finestraEco(_ v: [Bool], prima: Int, dopo: Int, _ regola: (_ aperti: Int, _ lunghezza: Int) -> Bool) -> [Bool] {
    let n = v.count
    var somme = [Int](repeating: 0, count: n + 1)
    for i in 0..<n { somme[i + 1] = somme[i] + (v[i] ? 1 : 0) }
    return (0..<n).map { i in
        let basso = max(0, i - prima), alto = min(n - 1, i + dopo)
        return regola(somme[alto + 1] - somme[basso], alto - basso + 1)
    }
}

/// Erosion and dilation with an element of `larghezza` frames; dilation uses the reflected
/// element, so opening and closing stay exact even with an even width. Nothing outside the edges
/// is looked at: the start and end of the meeting don't close on their own.
private func erosioneEco(_ v: [Bool], _ larghezza: Int) -> [Bool] {
    let centro = larghezza / 2
    return finestraEco(v, prima: centro, dopo: larghezza - 1 - centro) { $0 == $1 }
}

private func dilatazioneEco(_ v: [Bool], _ larghezza: Int) -> [Bool] {
    let centro = larghezza / 2
    return finestraEco(v, prima: larghezza - 1 - centro, dopo: centro) { aperti, _ in aperti > 0 }
}

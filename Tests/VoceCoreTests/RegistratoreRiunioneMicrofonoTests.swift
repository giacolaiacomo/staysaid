import AVFoundation
import Foundation
import Testing
@testable import VoceCore

private typealias Guardiano = GuardianoMicrofonoRiunione

// Le chiamate mutating stanno fuori da #expect: la macro può passare il ricevente come `$0` immutabile.
@Suite struct GuardianoMicrofonoRiunioneTests {
    @Test func conBufferRegolariNonRiaggancia() {
        var g = Guardiano(avviatoA: 0)
        for i in 1...200 {
            let t = Double(i) * 0.5
            let eventi = g.buffer(a: t - 0.1)
            #expect(eventi.isEmpty)
            let d = g.controlla(a: t)
            #expect(d == Guardiano.Decisione())
        }
    }

    @Test func senzaBufferDaUnSecondoEMezzoRiaggancia() {
        var g = Guardiano(avviatoA: 0)
        _ = g.buffer(a: 0.25)
        let d1 = g.controlla(a: 0.5)
        #expect(!d1.riaggancia)
        let d2 = g.controlla(a: 1.0)
        #expect(!d2.riaggancia)
        let d3 = g.controlla(a: 1.5)
        #expect(!d3.riaggancia)
        let d = g.controlla(a: 2.0)
        #expect(d.riaggancia)
        #expect(!d.codaNuova)
        #expect(d.eventi.isEmpty)
    }

    @Test func cambioDiDispositivoRiagganciaSubito() {
        var g = Guardiano(avviatoA: 0)
        let d = g.cambioDispositivo(a: 10)
        #expect(d.riaggancia)
        #expect(!d.codaNuova)
        // Durante il tentativo una seconda notifica non fa niente.
        let seconda = g.cambioDispositivo(a: 10.1)
        #expect(seconda == Guardiano.Decisione())
    }

    @Test func tentativiFallitiOgniMezzoSecondoSenzaLimiteEUnaSolaPersa() {
        var g = Guardiano(avviatoA: 0)
        let primo = g.cambioDispositivo(a: 1)
        #expect(primo.riaggancia)
        var perse: [Double] = []
        for i in 1...2_000 {
            g.esito(riuscito: false)
            let t = 1 + Double(i) * 0.5
            let d = g.controlla(a: t)
            #expect(d.riaggancia)
            #expect(!d.codaNuova)
            if d.eventi.contains(.persa) { perse.append(t) }
        }
        #expect(perse == [4.0])
    }

    @Test func persaTreSecondiDopoIlRiaggancioERipresaAlPrimoBuffer() {
        var g = Guardiano(avviatoA: 0)
        let primo = g.cambioDispositivo(a: 2)
        #expect(primo.riaggancia)
        g.esito(riuscito: true)
        let a25 = g.controlla(a: 2.5)
        #expect(a25.eventi.isEmpty)
        let a30 = g.controlla(a: 3.0)
        #expect(a30.eventi.isEmpty)
        // Motore partito ma muto: dopo 1,5 s si riaggancia, il buco resta aperto.
        let a35 = g.controlla(a: 3.5)
        #expect(a35.riaggancia)
        g.esito(riuscito: true)
        let a40 = g.controlla(a: 4.0)
        #expect(a40.eventi.isEmpty)
        let a45 = g.controlla(a: 4.5)
        #expect(a45.eventi.isEmpty)
        let a50 = g.controlla(a: 5.0)
        #expect(a50.eventi == [.persa])
        let a55 = g.controlla(a: 5.5)
        #expect(a55.eventi.isEmpty)
        let b56 = g.buffer(a: 5.6)
        #expect(b56 == [.ripresa])
        let b57 = g.buffer(a: 5.7)
        #expect(b57.isEmpty)
        let a60 = g.controlla(a: 6.0)
        #expect(a60 == Guardiano.Decisione())
    }

    @Test func riaggancioRiuscitoEntroTreSecondiNonDaPersa() {
        var g = Guardiano(avviatoA: 0)
        let primo = g.cambioDispositivo(a: 1)
        #expect(primo.riaggancia)
        g.esito(riuscito: true)
        let b13 = g.buffer(a: 1.3)
        #expect(b13.isEmpty)
        for i in 1...20 {
            let t = 1 + Double(i) * 0.5
            let eventi = g.buffer(a: t - 0.05)
            #expect(eventi.isEmpty)
            let d = g.controlla(a: t)
            #expect(d == Guardiano.Decisione())
        }
    }

    @Test func codaBloccataSiAbbandona() {
        var g = Guardiano(avviatoA: 0)
        let primo = g.cambioDispositivo(a: 0)
        #expect(primo.riaggancia)
        // Nessun esito: la chiamata di sistema non torna.
        let a05 = g.controlla(a: 0.5)
        #expect(!a05.riaggancia)
        let a10 = g.controlla(a: 1.0)
        #expect(!a10.riaggancia)
        let d = g.controlla(a: 1.5)
        #expect(d.riaggancia)
        #expect(d.codaNuova)
        // Il tentativo sulla coda nuova parte: niente persa prima dei 3 s dal primo riaggancio.
        g.esito(riuscito: true)
        let a20 = g.controlla(a: 2.0)
        #expect(a20 == Guardiano.Decisione())
    }

    @Test func bufferDelMotoreSostituitoNonChiudeIlBuco() {
        var g = Guardiano(avviatoA: 0)
        let primo = g.cambioDispositivo(a: 2)
        #expect(primo.riaggancia)
        g.lanciato(a: 2.01)
        let vecchio = g.buffer(a: 2.005)
        #expect(vecchio.isEmpty)
        let buco = g.inizioBuco
        #expect(buco == 2)
        g.esito(riuscito: false)
        var persa = false
        for i in 1...6 {
            let d = g.controlla(a: 2 + Double(i) * 0.5)
            if d.eventi.contains(.persa) { persa = true }
            g.esito(riuscito: false)
        }
        #expect(persa)
    }

    @Test func nienteRipresaSenzaPersa() {
        var g = Guardiano(avviatoA: 0)
        let primo = g.cambioDispositivo(a: 1)
        #expect(primo.riaggancia)
        let b12 = g.buffer(a: 1.2)
        #expect(b12.isEmpty)
        let buco = g.inizioBuco
        #expect(buco == nil)
    }

    @Test func risveglioDopoUnSonnoLungo() {
        var g = Guardiano(avviatoA: 0)
        _ = g.buffer(a: 10)
        // L'orologio del guardiano conta il sonno: al primo controllo dopo il risveglio si riaggancia.
        let d = g.controlla(a: 3_600)
        #expect(d.riaggancia)
        #expect(d.eventi.isEmpty)
        let buco = g.inizioBuco
        #expect(buco == 3_600)
    }
}

@Suite struct ConvertitoreMicrofonoRiunioneTests {
    @Test func da48kStereoA16kMonoConDurataGiusta() throws {
        let conv = try #require(ConvertitoreMicrofonoRiunione())
        let formato = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let totaleIngresso = 48_000 * 2
        let inizio: UInt64 = 1_000_000_000
        var host = inizio
        var frameDati = 0
        var totale = 0
        var picco: Int16 = 0
        var istanti: [UInt64] = []
        let raccogli: (UnsafeBufferPointer<Int16>, UInt64) -> Void = { campioni, h in
            totale += campioni.count
            picco = max(picco, campioni.map { $0 == .min ? .max : abs($0) }.max() ?? 0)
            istanti.append(h)
        }
        while frameDati < totaleIngresso {
            let n = min(4_096, totaleIngresso - frameDati)
            let b = try #require(AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: AVAudioFrameCount(n)))
            b.frameLength = AVAudioFrameCount(n)
            let canali = try #require(b.floatChannelData)
            for c in 0..<2 {
                for i in 0..<n {
                    canali[c][i] = Float(0.4 * sin(2 * Double.pi * 440 * Double(frameDati + i) / 48_000))
                }
            }
            conv.converti(b, host: host, consegna: raccogli)
            host += TempoMicrofonoRiunione.ticks(Double(n) / 48_000)
            frameDati += n
        }
        conv.svuota(consegna: raccogli)

        // 2 s a 16 kHz, a meno di 10 ms.
        #expect(abs(totale - 32_000) <= 160)
        #expect(picco > 8_000)
        #expect(istanti.first.map { $0 >= inizio } == true)
        #expect(istanti == istanti.sorted())
    }

    @Test func formatoUscita16kMonoIntero() throws {
        let conv = try #require(ConvertitoreMicrofonoRiunione())
        #expect(conv.formatoUscita.sampleRate == 16_000)
        #expect(conv.formatoUscita.channelCount == 1)
        #expect(conv.formatoUscita.commonFormat == .pcmFormatInt16)
    }

    @Test func svuotaSenzaConvertitoreNonConsegna() throws {
        let conv = try #require(ConvertitoreMicrofonoRiunione())
        var chiamate = 0
        conv.svuota { _, _ in chiamate += 1 }
        #expect(chiamate == 0)
    }
}

@Suite struct TempoMicrofonoRiunioneTests {
    @Test func hostDalMotoreSeValido() {
        let quando = AVAudioTime(hostTime: 123_456_789)
        #expect(TempoMicrofonoRiunione.hostPrimoCampione(quando, frame: 4_096, frequenza: 48_000) == 123_456_789)
    }

    @Test func hostNonValidoArrivoMenoDurata() {
        let quando = AVAudioTime(sampleTime: 0, atRate: 48_000)
        let prima = mach_absolute_time()
        let host = TempoMicrofonoRiunione.hostPrimoCampione(quando, frame: 48_000, frequenza: 48_000)
        let dopo = mach_absolute_time()
        let unSecondo = TempoMicrofonoRiunione.ticks(1)
        #expect(host + unSecondo >= prima)
        #expect(host + unSecondo <= dopo)
    }

    @Test func tickESecondiAndataERitorno() {
        let t = TempoMicrofonoRiunione.ticks(2.5)
        #expect(abs(TempoMicrofonoRiunione.secondi(t) - 2.5) < 1e-6)
        #expect(TempoMicrofonoRiunione.ticks(-1) == 0)
    }

    @Test func taglioInCodaQuandoSiAccoda() {
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 1_000, atteso: 1_000, quanti: 500, limite: 1_200) == 200)
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 1_000, atteso: 1_000, quanti: 500, limite: 2_000) == 500)
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 1_200, atteso: 1_200, quanti: 500, limite: 1_200) == 0)
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 1_300, atteso: 1_300, quanti: 500, limite: 1_200) == 0)
    }

    @Test func taglioDopoIlSilenzioDiRiempimento() {
        // Buco di 1 s: lo scrittore mette silenzio fino ad atteso, poi il pezzo.
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 0, atteso: 16_000, quanti: 800, limite: 16_400) == 400)
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 0, atteso: 16_000, quanti: 800, limite: 15_000) == 0)
    }

    @Test func taglioConPezzoInAnticipo() {
        // Lo scrittore toglie 2000 campioni in testa: vanno passati in più.
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 5_000, atteso: 3_000, quanti: 3_000, limite: 5_500) == 2_500)
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 5_000, atteso: 3_000, quanti: 1_500, limite: 5_500) == 1_500)
        #expect(TempoMicrofonoRiunione.campioniDaPassare(scritti: 5_000, atteso: 3_000, quanti: 3_000, limite: 5_000) == 2_000)
    }

    @Test func taglioRispettatoDalloScrittore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voce-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let origine = OrigineTempo(host: 1_000_000_000)
        let w = try ScrittoreAllineato(url: url, origine: origine)
        let limite = 16_000
        let pezzo = [Int16](repeating: 100, count: 3_200)
        var host = origine.host
        for _ in 0..<8 {
            let n = TempoMicrofonoRiunione.campioniDaPassare(
                scritti: TempoMicrofonoRiunione.campioni(w.durata),
                atteso: TempoMicrofonoRiunione.campioni(origine.secondi(a: host)),
                quanti: pezzo.count,
                limite: limite)
            if n > 0 { try pezzo.withUnsafeBufferPointer { try w.scrivi(UnsafeBufferPointer(rebasing: $0[..<n]), host: host) } }
            host += TempoMicrofonoRiunione.ticks(0.2)
        }
        try w.chiudi(a: origine.host + TempoMicrofonoRiunione.ticks(1))
        #expect(abs(w.durata - 1) < 0.001)
    }
}

@Suite struct RegistratoreRiunioneMicrofonoTests {
    @Test func fermaSenzaAvvioRestituisceZero() async {
        let r = RegistratoreRiunioneMicrofono()
        #expect(await r.ferma(a: mach_absolute_time()) == 0)
        #expect(await r.ferma(a: mach_absolute_time()) == 0)
    }
}

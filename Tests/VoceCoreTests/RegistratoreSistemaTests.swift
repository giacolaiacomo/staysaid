import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import VoceCore

/// Logica della traccia di sistema senza Core Audio: nessun test crea un tap.
struct RegistratoreSistemaTests {
    // MARK: Guardiano

    @Test func guardianoRiprovaConAtteseCrescenti() {
        var guardiano = GuardianoSistema()
        var agganciatoDa = 0.0
        var scatti: [Double] = []
        for i in 0...160 {
            let t = Double(i) * 0.5
            if guardiano.controlla(adesso: t, altroSuonaDa: 0, ultimoBuffer: nil, agganciatoDa: agganciatoDa) {
                scatti.append(t)
                agganciatoDa = t
            }
        }
        #expect(scatti == [1.5, 3.5, 8.5, 18.5, 48.5, 78.5])
    }

    @Test func guardianoRipartedaCapoQuandoArrivanoBuffer() {
        var guardiano = GuardianoSistema()
        var agganciatoDa = 0.0
        var scatti: [Double] = []
        for i in 0...40 {
            let t = Double(i) * 0.5
            // Dopo il secondo riaggancio i buffer arrivano da 4 s a 10 s, poi smettono.
            let buffer: Double? = t >= 4 ? min(t, 10) : nil
            if guardiano.controlla(adesso: t, altroSuonaDa: 0, ultimoBuffer: buffer, agganciatoDa: agganciatoDa) {
                scatti.append(t)
                agganciatoDa = t
            }
        }
        #expect(scatti == [1.5, 3.5, 11.5, 13.5, 18.5])
    }

    @Test func guardianoFermoSeNessunAltroSuona() {
        var guardiano = GuardianoSistema()
        for i in 0...200 {
            let r1 = guardiano.controlla(adesso: Double(i) * 0.5, altroSuonaDa: nil, ultimoBuffer: nil, agganciatoDa: 0)
            #expect(!r1)
        }
    }

    @Test func guardianoFermoSeArrivanoBuffer() {
        var guardiano = GuardianoSistema()
        for i in 0...200 {
            let t = Double(i) * 0.5
            let r2 = guardiano.controlla(adesso: t, altroSuonaDa: 0, ultimoBuffer: t, agganciatoDa: 0)
            #expect(!r2)
        }
    }

    @Test func guardianoAspettaUnSecondoEMezzoDiUscitaAperta() {
        var guardiano = GuardianoSistema()
        let r3 = guardiano.controlla(adesso: 2, altroSuonaDa: 1, ultimoBuffer: nil, agganciatoDa: 0)
        #expect(!r3)
        let r4 = guardiano.controlla(adesso: 2.5, altroSuonaDa: 1, ultimoBuffer: nil, agganciatoDa: 0)
        #expect(r4)
    }

    // MARK: Muta

    @Test func mutaSenzaBufferDopoCentoventiSecondi() {
        var muta = MutaSistema(inizio: 0)
        let r5 = muta.controlla(adesso: 119.9)
        #expect(!r5)
        let r6 = muta.controlla(adesso: 120)
        #expect(r6)
        let r7 = muta.controlla(adesso: 121)
        #expect(!r7)
        let r8 = muta.controlla(adesso: 1_000)
        #expect(!r8)
    }

    @Test func mutaConBufferSottoSoglia() {
        var muta = MutaSistema(inizio: 0)
        let zeri = [Int16](repeating: 0, count: 160)
        // Sinusoide di ampiezza 10: circa -73 dBFS.
        let fruscio = (0..<160).map { Int16(10 * sin(Double($0) * 0.3)) }
        var scatti: [Int] = []
        for t in 0...200 {
            muta.campioni(t.isMultiple(of: 2) ? zeri : fruscio, a: Double(t))
            if muta.controlla(adesso: Double(t)) { scatti.append(t) }
        }
        #expect(scatti == [120])
    }

    @Test func mutaSiRiarmaQuandoTornaUnSuono() {
        var muta = MutaSistema(inizio: 0)
        let suono = (0..<160).map { Int16(1_000 * sin(Double($0) * 0.3)) }
        let r9 = muta.controlla(adesso: 120)
        #expect(r9)
        muta.campioni(suono, a: 130)
        let r10 = muta.controlla(adesso: 249)
        #expect(!r10)
        let r11 = muta.controlla(adesso: 250)
        #expect(r11)
        let r12 = muta.controlla(adesso: 251)
        #expect(!r12)
    }

    @Test func unSuonoPrimaDelTempoRimandaLaMuta() {
        var muta = MutaSistema(inizio: 0)
        muta.campioni((0..<160).map { Int16(1_000 * sin(Double($0) * 0.3)) }, a: 60)
        let r13 = muta.controlla(adesso: 120)
        #expect(!r13)
        let r14 = muta.controlla(adesso: 179)
        #expect(!r14)
        let r15 = muta.controlla(adesso: 180)
        #expect(r15)
    }

    @Test func sogliaDiMenoSessantaDecibel() {
        #expect(!MutaSistema.sopraSoglia([Int16]()))
        #expect(!MutaSistema.sopraSoglia([Int16](repeating: 20, count: 100)))   // circa -64 dBFS
        #expect(MutaSistema.sopraSoglia([Int16](repeating: 50, count: 100)))    // circa -56 dBFS
    }

    // MARK: Perdita

    @Test func persaDopoTreSecondiDiErroreERipresaAlPrimoBuffer() {
        var perdita = PerditaSistema()
        let r16 = perdita.buffer()
        #expect(!r16)
        perdita.errore(a: 10)
        perdita.errore(a: 11)   // l'inizio resta il primo
        let r17 = perdita.controlla(adesso: 13)
        #expect(!r17)
        let r18 = perdita.controlla(adesso: 13.5)
        #expect(r18)
        let r19 = perdita.controlla(adesso: 20)
        #expect(!r19)
        perdita.agganciato()
        let r20 = perdita.buffer()
        #expect(r20)
        let r21 = perdita.buffer()
        #expect(!r21)
    }

    @Test func erroreBreveNonDiventaPersa() {
        var perdita = PerditaSistema()
        perdita.errore(a: 0)
        perdita.agganciato()
        let r22 = perdita.controlla(adesso: 10)
        #expect(!r22)
        let r23 = perdita.buffer()
        #expect(!r23)
    }

    // MARK: Conversione

    @Test func conversioneDa48kFloatMonoA16kConDurataGiusta() throws {
        let formato = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let convertitore = try #require(ConvertitoreSistema(da: formato))
        var uscita: [Int16] = []
        var fase = 0
        // 2 s in buffer da 10 ms.
        for _ in 0..<200 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: 480))
            buffer.frameLength = 480
            let canale = try #require(buffer.floatChannelData?[0])
            for i in 0..<480 {
                canale[i] = Float(0.5 * sin(2 * Double.pi * 440 * Double(fase) / 48_000))
                fase += 1
            }
            uscita += convertitore.converti(buffer)
        }
        uscita += convertitore.svuota()
        #expect(abs(uscita.count - 32_000) <= 160)
        #expect(MutaSistema.sopraSoglia(uscita))
        #expect(convertitore.svuota().isEmpty)
    }

    // MARK: Tempo

    @Test func hostDelPrimoCampione() {
        var tempo = AudioTimeStamp()
        tempo.mFlags = .hostTimeValid
        tempo.mHostTime = 123_456
        #expect(OrologioSistema.hostPrimoCampione(tempo, arrivo: 999_999_999, frame: 480, frequenza: 48_000) == 123_456)

        let senza = AudioTimeStamp()
        let arrivo: UInt64 = 10_000_000_000
        let atteso = arrivo - OrologioSistema.ticks(0.01)
        #expect(OrologioSistema.hostPrimoCampione(senza, arrivo: arrivo, frame: 480, frequenza: 48_000) == atteso)
    }

    @Test func campioniOltreIlLimiteScartati() {
        let host: UInt64 = 1_000_000
        let limite = host + OrologioSistema.ticks(0.5)
        #expect(abs(OrologioSistema.campioniEntro(limite: limite, host: host, quanti: 16_000) - 8_000) <= 1)
        #expect(OrologioSistema.campioniEntro(limite: limite, host: host, quanti: 100) == 100)
        #expect(OrologioSistema.campioniEntro(limite: host, host: limite, quanti: 100) == 0)
    }

    @Test func risveglioDalloScartoTraGliOrologi() {
        #expect(OrologioSistema.haDormito(deltaContinuo: 61, deltaAssoluto: 1))
        #expect(!OrologioSistema.haDormito(deltaContinuo: 1.05, deltaAssoluto: 1))
    }

    // MARK: Registratore

    @Test func fermaSenzaAvviaRestituisceZero() async {
        let registratore = RegistratoreSistema()
        #expect(await registratore.ferma(a: mach_absolute_time()) == 0)
        #expect(await registratore.ferma(a: mach_absolute_time()) == 0)
    }
}

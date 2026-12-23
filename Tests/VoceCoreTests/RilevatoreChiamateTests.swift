import Foundation
import Testing
@testable import VoceCore

private func proc(_ bundle: String, i: Bool = false, u: Bool = false) -> ProcessoAudio {
    ProcessoAudio(bundle: bundle, ingresso: i, uscita: u)
}

/// One cycle every 2 seconds, from `da` to `a` inclusive; `processi` says what is seen at each instant.
private func corri(
    _ m: inout MacchinaChiamate, da: TimeInterval = 0, a: TimeInterval, passo: TimeInterval = 2,
    _ processi: (TimeInterval) -> [ProcessoAudio]
) -> [(TimeInterval, PassoChiamata)] {
    var visti: [(TimeInterval, PassoChiamata)] = []
    var t = da
    while t <= a {
        for p in m.aggiorna(processi(t), adesso: t) { visti.append((t, p)) }
        t += passo
    }
    return visti
}

private let zoom = "us.zoom.xos"

@Test func laChiamataInizia_aQuattroSecondi_enonPrima() {
    var m = MacchinaChiamate()
    let r1 = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 0)
    #expect(r1.isEmpty)
    let r2 = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 2)
    #expect(r2.isEmpty)
    let r3 = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 3.9)
    #expect(r3.isEmpty)
    let r4 = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 4)
    #expect(r4 == [.iniziata(zoom)])
    let r5 = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 6)
    #expect(r5.isEmpty)
}

@Test func soloIngresso_dettatura_nonInizia() {
    var m = MacchinaChiamate()
    let visti = corri(&m, a: 300) { _ in [proc(zoom, i: true)] }
    #expect(visti.isEmpty)
}

@Test func ingressoEUscitaSuDueAppDiverse_nonInizia() {
    var m = MacchinaChiamate()
    let visti = corri(&m, a: 60) { _ in [proc("us.zoom.xos", i: true), proc("com.spotify.client", u: true)] }
    #expect(visti.isEmpty)
}

@Test func unaPausaPrimaDeiQuattroSecondi_riparteIlConto() {
    var m = MacchinaChiamate()
    _ = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 0)
    _ = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 2)
    _ = m.aggiorna([proc(zoom, i: true)], adesso: 3)
    let r6 = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 4)
    #expect(r6.isEmpty)
    let r7 = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 7.9)
    #expect(r7.isEmpty)
    let r8 = m.aggiorna([proc(zoom, i: true, u: true)], adesso: 8)
    #expect(r8 == [.iniziata(zoom)])
}

@Test func helperEAppSiSommano() {
    var m = MacchinaChiamate()
    let visti = corri(&m, a: 10) { _ in
        [proc("com.google.Chrome.helper", i: true), proc("com.google.Chrome", u: true)]
    }
    #expect(visti.map { $0.1 } == [.iniziata("com.google.Chrome")])
    #expect(visti.first?.0 == 4)
}

@Test func voceESnaplySiIgnorano() {
    var m = MacchinaChiamate()
    let visti = corri(&m, a: 60) { _ in
        [proc("it.gianlucola.voce", i: true, u: true), proc("com.snaply.app", i: true, u: true),
         proc("com.apple.CoreSpeech", i: true, u: true), proc("com.apple.VoiceMemos", i: true, u: true),
         proc("com.apple.QuickTimePlayerX", i: true, u: true), proc("com.apple.Siri", i: true, u: true),
         proc("com.apple.assistantd", i: true, u: true), proc("", i: true, u: true)]
    }
    #expect(visti.isEmpty)
}

@Test func unInterruzioneDiDieciSecondi_nonFinisce() {
    var m = MacchinaChiamate()
    let visti = corri(&m, a: 60) { t in
        (t >= 20 && t < 30) ? [] : [proc(zoom, i: true, u: true)]
    }
    #expect(visti.map { $0.1 } == [.iniziata(zoom)])
}

@Test func laChiamataFinisce_aTrentaSecondiDiSilenzio() {
    var m = MacchinaChiamate()
    // Active up to 20 (inclusive), off from the cycle at 22: ended at 22 + 30 = 52.
    let visti = corri(&m, a: 80) { t in t <= 20 ? [proc(zoom, i: true, u: true)] : [] }
    #expect(visti.map { $0.1 } == [.iniziata(zoom), .finita(zoom)])
    #expect(visti.last?.0 == 52)
}

@Test func forseFinita_aCentoVentiSecondi_unaVoltaSola() {
    var m = MacchinaChiamate()
    // Input off from the cycle at 10; output stays: maybe ended at 130, then nothing.
    let visti = corri(&m, a: 400) { t in t < 10 ? [proc(zoom, i: true, u: true)] : [proc(zoom, u: true)] }
    #expect(visti.map { $0.1 } == [.iniziata(zoom), .forseFinita(zoom)])
    #expect(visti.last?.0 == 130)
}

@Test func forseFinita_siRiarmaSeL_IngressoTorna() {
    var m = MacchinaChiamate()
    let visti = corri(&m, a: 600) { t in
        if t < 10 || (t >= 200 && t < 210) { return [proc(zoom, i: true, u: true)] }
        return [proc(zoom, u: true)]
    }
    #expect(visti.map { $0.1 } == [.iniziata(zoom), .forseFinita(zoom), .forseFinita(zoom)])
    #expect(visti.map { $0.0 } == [4, 130, 330])
}

@Test func dueAppInsieme_siSeguonoSeparatamente() {
    var m = MacchinaChiamate()
    let teams = "com.microsoft.teams2"
    let visti = corri(&m, a: 200) { t in
        var l: [ProcessoAudio] = []
        if t <= 40 { l.append(proc(zoom, i: true, u: true)) }
        if t >= 10 { l.append(proc(teams, i: true, u: true)) }
        return l
    }
    #expect(visti.map { $0.1 } == [.iniziata(zoom), .iniziata(teams), .finita(zoom)])
    #expect(visti.map { $0.0 } == [4, 14, 72])
}

@Test func chiamataNuova_dopoLaFine() {
    var m = MacchinaChiamate()
    let visti = corri(&m, a: 200) { t in
        (t <= 10 || (t >= 100 && t <= 120)) ? [proc(zoom, i: true, u: true)] : []
    }
    #expect(visti.map { $0.1 } == [.iniziata(zoom), .finita(zoom), .iniziata(zoom), .finita(zoom)])
    #expect(visti.map { $0.0 } == [4, 42, 104, 152])
}

@Test func radici_deiBundle() {
    #expect(MacchinaChiamate.radice(di: "com.google.Chrome.helper") == "com.google.Chrome")
    #expect(MacchinaChiamate.radice(di: "com.google.Chrome.helper.Renderer") == "com.google.Chrome")
    #expect(MacchinaChiamate.radice(di: "com.tinyspeck.slackmacgap.helper") == "com.tinyspeck.slackmacgap")
    #expect(MacchinaChiamate.radice(di: "us.zoom.xos") == "us.zoom.xos")
    #expect(MacchinaChiamate.radice(di: "com.apple.WebKit.GPU") == "com.apple.Safari")
    #expect(MacchinaChiamate.radice(di: "com.apple.WebKit.WebContent") == "com.apple.Safari")
    #expect(MacchinaChiamate.radice(di: "com.apple.avconferenced") == "com.apple.FaceTime")
    #expect(MacchinaChiamate.radice(di: "") == nil)
    #expect(MacchinaChiamate.radice(di: "it.gianlucola.voce") == nil)
    #expect(MacchinaChiamate.radice(di: "it.gianlucola.voce.helper") == nil)
}

@Test func safariESuoiProcessiWebKit_siSommano() {
    var m = MacchinaChiamate()
    let visti = corri(&m, a: 10) { _ in [proc("com.apple.WebKit.WebContent", i: true), proc("com.apple.WebKit.GPU", u: true)] }
    #expect(visti.map { $0.1 } == [.iniziata("com.apple.Safari")])
}

@Test func nomeDiUnaAppSconosciuta_eL_UltimaComponenteDellaRadice() {
    #expect(RilevatoreChiamate.nome(perRadice: "com.esempio.NonEsisteProprio") == "NonEsisteProprio")
}

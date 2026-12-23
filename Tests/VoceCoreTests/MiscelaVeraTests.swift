import Foundation
import Testing
@testable import VoceCore

/// Manual only, with STAYSAID_PROVA_MISCELA=<meeting folder>: prints numbers, never content.
@Suite struct MiscelaVeraTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STAYSAID_PROVA_MISCELA"] != nil))
    func numeri() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STAYSAID_PROVA_MISCELA"]!)
        let inizio = Date()
        let m = try MiscelaRiunione.volumi(di: dir.appendingPathComponent("microfono.m4a"))
        let s = try MiscelaRiunione.volumi(di: dir.appendingPathComponent("sistema.m4a"))
        let e = MiscelaRiunione.calcola(microfono: m, sistema: s)
        if ProcessInfo.processInfo.environment["STAYSAID_PROVA_FATTORE"] == nil {
        let uscita = FileManager.default.temporaryDirectory.appendingPathComponent("prova-miscela-\(UUID().uuidString).wav")
        let t = Date()
        try MiscelaRiunione.mescola(microfono: dir.appendingPathComponent("microfono.m4a"), sistema: dir.appendingPathComponent("sistema.m4a"), esito: e, in: uscita)
        let v = try MiscelaRiunione.volumi(di: uscita)
        try? FileManager.default.removeItem(at: uscita)
        print("MISCELA mescola in \(Date().timeIntervalSince(t)) s, finestre \(v.count), picco \(v.max() ?? 0)")
        }
        // Starts of the «Tu» lines (times only, from the file passed separately): how many fall with the microphone open.
        if let tempi = ProcessInfo.processInfo.environment["STAYSAID_PROVA_TEMPI"] {
            let inizi = tempi.split(separator: ",").compactMap { Double($0) }
            let dentro = inizi.filter { t in
                let da = Int(t / MiscelaRiunione.passo), a = min(e.microfonoAperto.count, da + 40)
                return da < a && e.microfonoAperto[da..<a].filter { $0 }.count >= 6
            }.count
            print("MISCELA battute Tu \(inizi.count), a microfono aperto \(dentro)")
        }
        func quota(_ v: [Bool]) -> Int { v.isEmpty ? 0 : 100 * v.filter { $0 }.count / v.count }
        let insieme = zip(e.microfonoAperto, e.sistemaAttivo).filter { $0 && $1 }.count * 100 / max(1, e.sistemaAttivo.filter { $0 }.count)
        func pct(_ v: [Float], _ q: Double) -> Float { v.isEmpty ? 0 : v.sorted()[min(v.count - 1, Int(Double(v.count) * q))] }
        let n = min(m.count, s.count)
        var rapporti: [Float] = [], soli: [Float] = []
        for i in 6..<n {
            let vicino = s[(i - 6)...i].max()!
            if e.sistemaAttivo[i] { rapporti.append(m[i] / max(vicino, 1e-6)) } else if !e.sistemaAttivo[(i - 6)...i].contains(true) { soli.append(m[i]) }
        }
        print("MISCELA rapporto mic/sis mentre parlano: p10 \(pct(rapporti, 0.1)) p50 \(pct(rapporti, 0.5)) p75 \(pct(rapporti, 0.75)) p90 \(pct(rapporti, 0.9)) p97 \(pct(rapporti, 0.97))")
        print("MISCELA mic quando gli altri tacciono: p20 \(pct(soli, 0.2)) p50 \(pct(soli, 0.5)) p80 \(pct(soli, 0.8)) p95 \(pct(soli, 0.95)); sis attivo p50 \(pct(zip(s, e.sistemaAttivo).filter { $0.1 }.map { $0.0 }, 0.5)); sis p20 \(pct(s, 0.2)) mic p20 \(pct(m, 0.2))")
        print("MISCELA finestre \(m.count) secondi di calcolo \(Date().timeIntervalSince(inizio)) guadMic \(e.guadagnoMicrofono) guadSis \(e.guadagnoSistema) micAperto \(quota(e.microfonoAperto))% sistemaAttivo \(quota(e.sistemaAttivo))% micAperto mentre parlano gli altri \(insieme)%")
    }
}

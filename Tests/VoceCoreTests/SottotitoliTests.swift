import Foundation
import Testing
@testable import VoceCore

private func battuta(_ inizio: Double, _ fine: Double, _ testo: String, _ tempi: [Double] = []) -> Battuta {
    var b = Battuta(parlante: .tu, inizio: inizio, fine: fine, testo: testo)
    b.tempi = tempi
    return b
}

private func riunione(_ battute: [Battuta], chi: String = "Tu") -> (testo: TestoRiunione, tempi: [TempiBattuta]) {
    let righe = battute.enumerated().map { TestoRiunione.Riga(id: $0.offset, tempo: $0.element.inizio, chi: chi, testo: $0.element.testo) }
    return (TestoRiunione(righe: righe), battute.map { TempiBattuta($0) })
}

private struct Sottotitolo {
    let numero: Int
    let inizio: Double
    let fine: Double
    let righe: [String]
    var testo: String { righe.joined(separator: " ") }
}

private func secondi(_ orario: String) -> Double {
    let pezzi = orario.replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
    return pezzi.reduce(0) { $0 * 60 + $1 }
}

private func letti(_ srt: String) -> [Sottotitolo] {
    srt.components(separatedBy: "\n\n").filter { !$0.isEmpty }.map { blocco in
        let linee = blocco.components(separatedBy: "\n")
        let orari = linee[1].components(separatedBy: " --> ")
        return Sottotitolo(numero: Int(linee[0]) ?? 0, inizio: secondi(orari[0]), fine: secondi(orari[1]), righe: Array(linee.dropFirst(2)))
    }
}

private func parole(_ quante: Int) -> String { Array(repeating: "parola", count: quante).joined(separator: " ") }

@Suite struct SottotitoliTests {
    @Test func shortLineMakesOneBlock() {
        let r = riunione([battuta(1, 2.5, "ciao a tutti", [1, 1.5, 2])])
        let srt = Sottotitoli.srt(testo: r.testo, tempi: r.tempi) { $0 }
        #expect(srt == "1\n00:00:01,000 --> 00:00:02,500\nTu: ciao a tutti\n\n")
    }

    @Test func longLineIsSplit() {
        let r = riunione([battuta(0, 20, parole(40), (0..<40).map { Double($0) * 0.5 })])
        let blocchi = letti(Sottotitoli.srt(testo: r.testo, tempi: r.tempi) { $0 })
        #expect(blocchi.count > 1)
        #expect(blocchi.allSatisfy { $0.testo.count <= 84 && $0.fine - $0.inizio <= 7.001 })
        #expect(blocchi.dropFirst().first?.inizio == blocchi.first?.fine)
        #expect(blocchi.first?.testo.hasPrefix("Tu: ") == true)
        #expect(blocchi.dropFirst().allSatisfy { !$0.testo.contains("Tu:") })
    }

    @Test func correctedTextWithDifferentWordCount() {
        let r = riunione([battuta(0, 20, parole(30), (0..<10).map { Double($0) * 2 })])
        let blocchi = letti(Sottotitoli.srt(testo: r.testo, tempi: r.tempi) { $0 })
        #expect(blocchi.count > 1)
        #expect(zip(blocchi, blocchi.dropFirst()).allSatisfy { $0.inizio <= $1.inizio })
        #expect(blocchi.map(\.testo).joined(separator: " ") == "Tu: " + parole(30))
    }

    @Test func noTimesFallsBackToTheTextMinutes() {
        let r = riunione([battuta(65, 66, "prima"), battuta(70, 71, "seconda")])
        let blocchi = letti(Sottotitoli.srt(testo: r.testo, tempi: []) { $0 })
        #expect(blocchi.map(\.inizio) == [65, 70])
        #expect(blocchi.map(\.fine) == [70, 75])
    }

    @Test func differentCountFallsBackToTheTextMinutes() {
        let r = riunione([battuta(65, 66, "prima"), battuta(70, 71, "seconda")])
        let blocchi = letti(Sottotitoli.srt(testo: r.testo, tempi: [TempiBattuta(battuta(1, 2, "altra", [1]))]) { $0 })
        #expect(blocchi.map(\.inizio) == [65, 70])
        #expect(blocchi.map(\.fine) == [70, 75])
    }

    @Test func blocksAreSortedByStart() {
        let r = riunione([battuta(10, 11, "dopo", [10]), battuta(2, 3, "prima", [2])])
        let blocchi = letti(Sottotitoli.srt(testo: r.testo, tempi: r.tempi) { $0 })
        #expect(blocchi.map(\.testo) == ["Tu: prima", "Tu: dopo"])
        #expect(blocchi.map(\.numero) == [1, 2])
    }

    @Test func marksAndPausesAreSkipped() {
        let segno = TestoRiunione.Riga(id: 0, tempo: 1, chi: nil, testo: "Segno")
        let detta = TestoRiunione.Riga(id: 1, tempo: 2, chi: "Tu", testo: "eccomi")
        let tempi = [TempiBattuta(battuta(2, 3, "eccomi", [2]))]
        let srt = Sottotitoli.srt(testo: TestoRiunione(righe: [segno, detta]), tempi: tempi) { $0 }
        #expect(srt == "1\n00:00:02,000 --> 00:00:03,000\nTu: eccomi\n\n")
        #expect(Sottotitoli.srt(testo: TestoRiunione(righe: [segno]), tempi: []) { $0 } == "")
    }

    @Test func shownNameIsApplied() {
        let r = riunione([battuta(0, 1, "ciao", [0])], chi: "Persona 2")
        let blocchi = letti(Sottotitoli.srt(testo: r.testo, tempi: r.tempi) { $0 == "Persona 2" ? "Anna" : $0 })
        #expect(blocchi.map(\.testo) == ["Anna: ciao"])
    }

    @Test func longBlockGoesOnTwoRows() {
        let r = riunione([battuta(0, 5, parole(10), (0..<10).map { Double($0) * 0.5 })])
        let blocchi = letti(Sottotitoli.srt(testo: r.testo, tempi: r.tempi) { $0 })
        #expect(blocchi.count == 1)
        #expect(blocchi.first?.righe.count == 2)
        #expect((blocchi.first?.righe.first?.count ?? .max) <= 42)
        #expect(blocchi.first?.testo == "Tu: " + parole(10))
    }
}

@Test func aLineJustOverTheLimitSplitsIntoSimilarHalves() {
    // 15 words of 6 letters with the name: 108 characters, two subtitles.
    let testo = parole(15)
    let r = riunione([battuta(0, 10, testo, (0..<15).map { Double($0) * 0.6 })])
    let sottotitoli = letti(Sottotitoli.srt(testo: r.testo, tempi: r.tempi, nome: { $0 }))
    #expect(sottotitoli.count == 2)
    let corto = sottotitoli.map(\.testo.count).min() ?? 0
    #expect(corto >= 40)
}

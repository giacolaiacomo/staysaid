import Foundation
import PDFKit
import Testing
@testable import VoceCore

private func riga(_ id: Int, _ testo: String, tempo: Double = 0, chi: String? = "Tu") -> TestoRiunione.Riga {
    TestoRiunione.Riga(id: id, tempo: tempo, chi: chi, testo: testo)
}

private func documento(_ righe: [TestoRiunione.Riga], recap: String? = nil, nome: (String) -> String = { $0 }) -> PDFDocument? {
    PDFDocument(data: PdfRiunione.dati(titolo: "Riunione di prova", sottotitolo: "Sottotitolo di prova",
                                       testo: TestoRiunione(righe: righe), recap: recap, nome: nome))
}

@Suite struct PdfRiunioneTests {
    @Test func onePageWithTitleNameAndLine() throws {
        let pdf = try #require(documento([riga(0, "cominciamo pure")]))
        let scritto = pdf.string ?? ""
        #expect(pdf.pageCount == 1)
        #expect(scritto.contains("Riunione di prova"))
        #expect(scritto.contains("Sottotitolo di prova"))
        #expect(scritto.contains("Tu"))
        #expect(scritto.contains("cominciamo pure"))
    }

    @Test func manyLinesGoOnMorePages() throws {
        let righe = (0..<400).map { riga($0, $0 == 399 ? "arrivederci" : "una battuta", tempo: Double($0)) }
        let pdf = try #require(documento(righe))
        #expect(pdf.pageCount > 1)
        #expect(pdf.page(at: pdf.pageCount - 1)?.string?.contains("arrivederci") == true)
    }

    @Test func minuteWithAndWithoutHours() throws {
        let pdf = try #require(documento([riga(0, "uno", tempo: 65), riga(1, "due", tempo: 3665)]))
        let scritto = pdf.string ?? ""
        #expect(scritto.contains("01:05"))
        #expect(scritto.contains("1:01:05"))
    }

    @Test func markLineIsWritten() throws {
        let pdf = try #require(documento([riga(0, "Segnalibro", chi: nil)]))
        #expect(pdf.string?.contains("Segnalibro") == true)
    }

    @Test func shownNameIsApplied() throws {
        let pdf = try #require(documento([riga(0, "ciao", chi: "Persona 2")]) { $0 == "Persona 2" ? "Anna" : $0 })
        let scritto = pdf.string ?? ""
        #expect(scritto.contains("Anna"))
        #expect(!scritto.contains("Persona 2"))
    }

    @Test func recapComesBeforeTheTranscript() throws {
        let pdf = try #require(documento([riga(0, "cominciamo pure")],
                                         recap: "Recap\n\nDecisions\n- [00:05] Print three hundred copies."))
        let scritto = pdf.string ?? ""
        let punto = try #require(scritto.range(of: "Print three hundred copies."))
        let battuta = try #require(scritto.range(of: "cominciamo pure"))
        #expect(punto.lowerBound < battuta.lowerBound)
    }

    @Test func noRecapTitleWithoutARecap() throws {
        let pdf = try #require(documento([riga(0, "cominciamo pure")]))
        #expect(pdf.string?.contains("Recap") == false)
    }
}

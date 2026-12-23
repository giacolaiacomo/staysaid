import AppKit
import CoreText
import Foundation

/// A meeting as a PDF: title, a line under it, then every line with who spoke and when.
public enum PdfRiunione {
    private static let margine: CGFloat = 56
    /// Where the name starts, and where wrapped lines come back to.
    private static let rientro: CGFloat = 44
    private static let altezzaPiede: CGFloat = 30

    /// A4 pages. `sottotitolo` is the line under the title (date, length, people), already written out.
    /// `recap` is the recap already written out, its title on the first line: it goes before the transcript.
    /// `nome` turns the name stored in the file into the one to show.
    public static func dati(titolo: String, sottotitolo: String, testo: TestoRiunione, recap: String? = nil,
                            nome: (String) -> String) -> Data {
        let uscita = NSMutableData()
        var foglio = CGRect(x: 0, y: 0, width: 595, height: 842)
        let informazioni = [kCGPDFContextTitle as String: titolo] as CFDictionary
        guard let consumatore = CGDataConsumer(data: uscita),
              let contesto = CGContext(consumer: consumatore, mediaBox: &foglio, informazioni) else { return Data() }

        let documento = componi(titolo: titolo, sottotitolo: sottotitolo, testo: testo, recap: recap, nome: nome)
        let impaginatore = CTFramesetterCreateWithAttributedString(documento as CFAttributedString)
        let utile = CGPath(rect: foglio.insetBy(dx: margine, dy: margine), transform: nil)
        var inizio = 0, pagina = 1
        repeat {
            contesto.beginPDFPage(nil)
            contesto.textMatrix = .identity
            let riquadro = CTFramesetterCreateFrame(impaginatore, CFRange(location: inizio, length: 0), utile, nil)
            CTFrameDraw(riquadro, contesto)
            piede("\(suUnaRiga(titolo)) · \(pagina)", in: contesto, foglio: foglio)
            contesto.endPDFPage()
            let visibile = CTFrameGetVisibleStringRange(riquadro)
            // Nothing fits: stop instead of adding empty pages forever.
            guard visibile.length > 0 else { break }
            inizio = visibile.location + visibile.length
            pagina += 1
        } while inizio < documento.length
        contesto.closePDF()
        return uscita as Data
    }

    /// The whole document as one string, without a final line break so that no empty page follows.
    private static func componi(titolo: String, sottotitolo: String, testo: TestoRiunione, recap: String?,
                                nome: (String) -> String) -> NSAttributedString {
        let scuro = grigio(0x14), chiaro = grigio(0x6B)
        let normale = NSFont.systemFont(ofSize: 10.5)
        let forte = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let corsivo = NSFont(descriptor: normale.fontDescriptor.withSymbolicTraits(.italic), size: 10.5) ?? normale
        let minuti = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)

        var paragrafi: [NSAttributedString] = []
        let conSottotitolo = !sottotitolo.isEmpty
        paragrafi.append(pezzo(suUnaRiga(titolo), NSFont.systemFont(ofSize: 20, weight: .semibold), scuro,
                               stile: intestazione(dopo: conSottotitolo ? 4 : 14)))
        if conSottotitolo {
            paragrafi.append(pezzo(suUnaRiga(sottotitolo), normale, chiaro, stile: intestazione(dopo: 14)))
        }

        if let recap = recap?.trimmingCharacters(in: .whitespacesAndNewlines), !recap.isEmpty {
            // Empty lines are kept: they are what separates the sections.
            let righe = recap.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let corpo = NSMutableParagraphStyle()
            corpo.lineHeightMultiple = 1.25
            let ultima = NSMutableParagraphStyle()
            ultima.lineHeightMultiple = 1.25
            ultima.paragraphSpacing = 20
            for (n, riga) in righe.enumerated() {
                paragrafi.append(pezzo(String(riga), n == 0 ? forte : normale, scuro,
                                       stile: n == righe.count - 1 ? ultima : corpo))
            }
        }

        let stile = NSMutableParagraphStyle()
        stile.tabStops = [NSTextTab(textAlignment: .left, location: rientro)]
        stile.headIndent = rientro
        stile.paragraphSpacing = 6
        stile.lineHeightMultiple = 1.25
        for riga in testo.righe {
            // A line separator wraps under the name; a line break would start again from the margin.
            let detto = riga.testo.split(whereSeparator: \.isNewline).joined(separator: "\u{2028}")
            let paragrafo = NSMutableAttributedString()
            paragrafo.append(pezzo(minuto(riga.tempo) + "\t", minuti, chiaro, stile: stile))
            if let chi = riga.chi {
                paragrafo.append(pezzo(nome(chi) + "  ", forte, scuro, stile: stile))
                paragrafo.append(pezzo(detto, normale, scuro, stile: stile))
            } else {
                paragrafo.append(pezzo(detto, corsivo, chiaro, stile: stile))
            }
            paragrafi.append(paragrafo)
        }

        let documento = NSMutableAttributedString()
        for (n, paragrafo) in paragrafi.enumerated() {
            documento.append(paragrafo)
            // The line break takes the style of the paragraph it closes.
            if n < paragrafi.count - 1, documento.length > 0 {
                let attributi = documento.attributes(at: documento.length - 1, effectiveRange: nil)
                documento.append(NSAttributedString(string: "\n", attributes: attributi))
            }
        }
        return documento
    }

    private static func piede(_ scritta: String, in contesto: CGContext, foglio: CGRect) {
        let font = NSFont.systemFont(ofSize: 8.5)
        let intera = CTLineCreateWithAttributedString(pezzo(scritta, font, grigio(0x6B)) as CFAttributedString)
        let puntini = CTLineCreateWithAttributedString(pezzo("…", font, grigio(0x6B)) as CFAttributedString)
        // A long title is cut in the middle, so the page number stays.
        let riga = CTLineCreateTruncatedLine(intera, Double(foglio.width - margine * 2), .middle, puntini) ?? intera
        let larghezza = CTLineGetTypographicBounds(riga, nil, nil, nil)
        contesto.textMatrix = .identity
        contesto.textPosition = CGPoint(x: (foglio.width - CGFloat(larghezza)) / 2, y: altezzaPiede)
        CTLineDraw(riga, contesto)
    }

    private static func intestazione(dopo spazio: CGFloat) -> NSParagraphStyle {
        let stile = NSMutableParagraphStyle()
        stile.paragraphSpacing = spazio
        return stile
    }

    private static func pezzo(_ scritta: String, _ font: NSFont, _ colore: CGColor,
                              stile: NSParagraphStyle? = nil) -> NSAttributedString {
        var attributi: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): colore,
        ]
        if let stile { attributi[.paragraphStyle] = stile }
        return NSAttributedString(string: scritta, attributes: attributi)
    }

    private static func grigio(_ valore: Int) -> CGColor {
        let parte = CGFloat(valore) / 255
        return CGColor(srgbRed: parte, green: parte, blue: parte, alpha: 1)
    }

    private static func suUnaRiga(_ scritta: String) -> String {
        scritta.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// `mm:ss`, `h:mm:ss` past the hour.
    private static func minuto(_ tempo: TimeInterval) -> String {
        let secondi = Int(max(0, tempo))
        return secondi < 3600
            ? String(format: "%02ld:%02ld", secondi / 60, secondi % 60)
            : String(format: "%ld:%02ld:%02ld", secondi / 3600, secondi / 60 % 60, secondi % 60)
    }
}

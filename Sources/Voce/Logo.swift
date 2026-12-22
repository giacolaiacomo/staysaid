import AppKit
import SwiftUI
import VoceCore

extension Color {
    /// Il colore di Voce, lo stesso dell'icona.
    static let vermiglio = Color(.sRGB, red: 0xD9 / 255, green: 0x58 / 255, blue: 0x3B / 255)
    /// Fondo della finestra e segno sull'icona.
    static let carta = Color(.sRGB, red: 0xF1 / 255, green: 0xE9 / 255, blue: 0xDC / 255)
    /// Testo e barra delle schede.
    static let inchiostro = Color(.sRGB, red: 0x2C / 255, green: 0x1F / 255, blue: 0x1A / 255)
}

/// L'icona dell'app in piccolo: quadrato vermiglio con il segno color carta.
struct IconaVoce: View {
    let lato: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: lato * 0.24, style: .continuous)
            .fill(Color.vermiglio)
            .overlay(LogoVoce().fill(Color.carta).padding(lato * 0.17))
            .frame(width: lato, height: lato)
            .accessibilityHidden(true)
    }
}

/// Il segno di Voce come forma SwiftUI.
struct LogoVoce: Shape {
    func path(in rect: CGRect) -> Path { Path(SegnoVoce.percorso(in: rect)) }
}

/// Il glifo della barra dei menu: il segno, con un pallino mentre registra. Template, come le icone di sistema.
enum GlifoBarra {
    static func immagine(registra: Bool, attenuato: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 24, height: 16), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setFillColor(NSColor.black.withAlphaComponent(attenuato ? 0.4 : 1).cgColor)
            ctx.addPath(SegnoVoce.percorso(in: CGRect(x: 3, y: 0.5, width: 12, height: 15)))
            ctx.fillPath()
            if registra {
                ctx.fillEllipse(in: CGRect(x: 19, y: 1.5, width: 4.5, height: 4.5))
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Staysaid"
        return img
    }
}

import AppKit
import SwiftUI
import VoceCore

extension Color {
    /// Staysaid's color, the same as the icon.
    static let vermiglio = Color(.sRGB, red: 0xD9 / 255, green: 0x58 / 255, blue: 0x3B / 255)
    /// Window background and mark on the icon.
    static let carta = Color(.sRGB, red: 0xF1 / 255, green: 0xE9 / 255, blue: 0xDC / 255)
    /// Text and tab bar.
    static let inchiostro = Color(.sRGB, red: 0x2C / 255, green: 0x1F / 255, blue: 0x1A / 255)
}

/// The app icon in small: vermilion square with the paper-colored mark.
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

/// Staysaid's mark as a SwiftUI shape.
struct LogoVoce: Shape {
    func path(in rect: CGRect) -> Path { Path(SegnoVoce.percorso(in: rect)) }
}

/// The menu bar glyph: the mark, with a dot while recording. Template, like the system icons.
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

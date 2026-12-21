import CoreGraphics

/// Il segno di Voce: una V di tre righe parallele, fondo tondo e cime tagliate in orizzontale.
/// Unica fonte del disegno: icona, barra dei menu e pillole.
public enum SegnoVoce {
    /// Proporzione larghezza / altezza del segno.
    public static var proporzione: CGFloat { contorno.boundingBox.width / contorno.boundingBox.height }

    /// Il segno pieno, centrato e scalato per stare dentro `rect` senza deformarsi.
    /// Coordinate con la y verso il basso (SwiftUI, AppKit flipped); per CoreGraphics si capovolge il contesto.
    public static func percorso(in rect: CGRect) -> CGPath {
        let b = contorno.boundingBox
        let scala = min(rect.width / b.width, rect.height / b.height)
        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scala, y: scala)
            .translatedBy(x: -b.midX, y: -b.midY)
        return contorno.copy(using: &t) ?? contorno
    }

    /// Tre righe con lo stesso centro di curva: le braccia restano parallele, il fondo si allarga verso l'esterno.
    /// Coordinate con la y verso il basso. CGPath è immutabile: leggerlo da più thread è sicuro.
    nonisolated(unsafe) private static let contorno: CGPath = {
        let spessore: CGFloat = 17
        let passo: CGFloat = spessore + 5
        let primoRaggio: CGFloat = 15
        let apertura: CGFloat = 33 * .pi / 180   // braccia rispetto alla verticale
        let centro = CGPoint(x: 0, y: 0)
        let cima: CGFloat = -82
        let su = CGVector(dx: sin(apertura), dy: -cos(apertura))
        var segno = CGMutablePath() as CGPath
        for riga in 0..<3 {
            let r = primoRaggio + CGFloat(riga) * passo
            let sinistra = CGPoint(x: centro.x - r * cos(apertura), y: centro.y + r * sin(apertura))
            let destra = CGPoint(x: centro.x + r * cos(apertura), y: centro.y + r * sin(apertura))
            let linea = CGMutablePath()
            linea.move(to: CGPoint(x: sinistra.x - 200 * su.dx, y: sinistra.y + 200 * su.dy))
            linea.addLine(to: sinistra)
            linea.addArc(center: centro, radius: r, startAngle: .pi - apertura, endAngle: apertura, clockwise: true)
            linea.addLine(to: CGPoint(x: destra.x + 200 * su.dx, y: destra.y + 200 * su.dy))
            let tratto = linea.copy(strokingWithWidth: spessore, lineCap: .butt, lineJoin: .round, miterLimit: 10)
            segno = segno.union(tratto)
        }
        let sotto = CGPath(rect: CGRect(x: -500, y: cima, width: 1000, height: 1000), transform: nil)
        return segno.intersection(sotto)
    }()
}

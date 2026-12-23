import CoreGraphics

/// The Staysaid mark: an S made of three parallel lines, with straight-cut ends.
/// Single source of the drawing: icon, menu bar, pills and welcome animation.
public enum SegnoVoce {
    /// Thickness of one line, in the mark's units.
    public static let spessore: CGFloat = 6.4

    /// Width / height ratio of the mark.
    public static var proporzione: CGFloat { riquadro.width / riquadro.height }

    /// The mark's bounding box in its own units, with y pointing down.
    public static var riquadro: CGRect { contorno.boundingBox }

    /// The filled mark, centered and scaled to fit inside `rect` without distortion.
    /// Coordinates with y pointing down (SwiftUI, flipped AppKit); for CoreGraphics, flip the context.
    public static func percorso(in rect: CGRect) -> CGPath {
        let b = contorno.boundingBox
        let scala = min(rect.width / b.width, rect.height / b.height)
        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scala, y: scala)
            .translatedBy(x: -b.midX, y: -b.midY)
        return contorno.copy(using: &t) ?? contorno
    }

    /// The three lines as evenly spaced points, from the bottom-left end to the top-right one.
    /// They keep a fixed distance from each other all along the S.
    public static func righe(punti: Int) -> [[CGPoint]] {
        let fitta = centro(campioni: 720)
        return [-1, 0, 1].map { lato in
            let spostata = scostata(fitta, di: CGFloat(lato) * passo)
            return Array(aPassoCostante(spostata, punti: punti).reversed())
        }
    }

    private static let passo: CGFloat = spessore * 2  // line plus gap

    /// The middle line: three curves, from the top-right end to the bottom-left one.
    /// The ends finish vertically, so the cut is horizontal and the S stands upright.
    private static let curve: [[CGPoint]] = [
        [CGPoint(x: 26, y: -20), CGPoint(x: 26, y: -41), CGPoint(x: -26, y: -41), CGPoint(x: -26, y: -19)],
        [CGPoint(x: -26, y: -19), CGPoint(x: -26, y: 3), CGPoint(x: 26, y: -5), CGPoint(x: 26, y: 19)],
        [CGPoint(x: 26, y: 19), CGPoint(x: 26, y: 41), CGPoint(x: -26, y: 41), CGPoint(x: -26, y: 20)],
    ]

    private static func centro(campioni: Int) -> [CGPoint] {
        let perCurva = campioni / curve.count
        return curve.enumerated().flatMap { indice, c -> [CGPoint] in
            (0..<perCurva).compactMap { n -> CGPoint? in
                if indice > 0 && n == 0 { return nil }   // the first point is the last one of the previous curve
                let t = CGFloat(n) / CGFloat(perCurva - 1), u = 1 - t
                let k0 = u * u * u, k1 = 3 * u * u * t, k2 = 3 * u * t * t, k3 = t * t * t
                return CGPoint(x: k0 * c[0].x + k1 * c[1].x + k2 * c[2].x + k3 * c[3].x,
                               y: k0 * c[0].y + k1 * c[1].y + k2 * c[2].y + k3 * c[3].y)
            }
        }
    }

    private static func scostata(_ linea: [CGPoint], di d: CGFloat) -> [CGPoint] {
        guard d != 0 else { return linea }
        return linea.indices.map { i in
            let prima = linea[max(i - 1, 0)], dopo = linea[min(i + 1, linea.count - 1)]
            let dx = dopo.x - prima.x, dy = dopo.y - prima.y
            let lunga = max((dx * dx + dy * dy).squareRoot(), 0.0001)
            return CGPoint(x: linea[i].x - dy / lunga * d, y: linea[i].y + dx / lunga * d)
        }
    }

    private static func aPassoCostante(_ linea: [CGPoint], punti: Int) -> [CGPoint] {
        var somme: [CGFloat] = [0]
        for i in 1..<linea.count {
            let dx = linea[i].x - linea[i - 1].x, dy = linea[i].y - linea[i - 1].y
            somme.append(somme[i - 1] + (dx * dx + dy * dy).squareRoot())
        }
        let totale = somme[somme.count - 1]
        var j = 1
        return (0..<punti).map { n in
            let s = totale * CGFloat(n) / CGFloat(max(punti - 1, 1))
            while j < linea.count - 1 && somme[j] < s { j += 1 }
            let tratto = max(somme[j] - somme[j - 1], 0.0001)
            let k = min(max((s - somme[j - 1]) / tratto, 0), 1)
            return CGPoint(x: linea[j - 1].x + (linea[j].x - linea[j - 1].x) * k,
                           y: linea[j - 1].y + (linea[j].y - linea[j - 1].y) * k)
        }
    }

    /// CGPath is immutable: reading it from multiple threads is safe.
    nonisolated(unsafe) private static let contorno: CGPath = {
        var segno = CGMutablePath() as CGPath
        for riga in righe(punti: 240) {
            let linea = CGMutablePath()
            linea.addLines(between: riga)
            let tratto = linea.copy(strokingWithWidth: spessore, lineCap: .butt, lineJoin: .round, miterLimit: 10)
            segno = segno.union(tratto)
        }
        return segno
    }()
}

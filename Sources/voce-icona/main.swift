import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VoceCore

// Scrive <cartella>/Voce.iconset con tutte le misure di macOS. Lo usa scripts/pacchetto.sh.
// Icona flat: fondo vermiglio, segno color carta, niente ombre.

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("uso: voce-icona <cartella>\n".utf8))
    exit(2)
}
let cartella = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Voce.iconset")
try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)

let vermiglio = CGColor(srgbRed: 0xE5 / 255, green: 0x40 / 255, blue: 0x2B / 255, alpha: 1)
let carta = CGColor(srgbRed: 0xF4 / 255, green: 0xF0 / 255, blue: 0xEA / 255, alpha: 1)

func disegna(lato: Int) throws -> CGImage {
    let s = CGFloat(lato) / 1024
    guard let ctx = CGContext(data: nil, width: lato, height: lato, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw NSError(domain: "voce-icona", code: 1)
    }
    // y verso il basso, come il segno.
    ctx.translateBy(x: 0, y: CGFloat(lato))
    ctx.scaleBy(x: 1, y: -1)
    // Griglia delle icone macOS: corpo di 824 su 1024, angoli di 185.
    let corpo = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    ctx.addPath(CGPath(roundedRect: corpo, cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil))
    ctx.setFillColor(vermiglio)
    ctx.fillPath()
    let segno = corpo.insetBy(dx: 120 * s, dy: 120 * s)
    ctx.addPath(SegnoVoce.percorso(in: segno))
    ctx.setFillColor(carta)
    ctx.fillPath()
    guard let img = ctx.makeImage() else { throw NSError(domain: "voce-icona", code: 2) }
    return img
}

for punti in [16, 32, 128, 256, 512] {
    for scala in [1, 2] {
        let nome = scala == 1 ? "icon_\(punti)x\(punti).png" : "icon_\(punti)x\(punti)@2x.png"
        let url = cartella.appendingPathComponent(nome) as CFURL
        guard let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "voce-icona", code: 3)
        }
        CGImageDestinationAddImage(dest, try disegna(lato: punti * scala), nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "voce-icona", code: 4) }
    }
}
print("voce-icona: \(cartella.path)")

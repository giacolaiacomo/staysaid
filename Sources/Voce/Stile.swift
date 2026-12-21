import AppKit
import CoreText
import SwiftUI
import VoceCore

/// Il carattere dei titoli: Bricolage Grotesque (licenza OFL), dentro l'app. Il testo corrente resta quello di sistema.
enum Caratteri {
    private static let famiglia = "Bricolage Grotesque"

    /// Vero se il file del carattere e' stato trovato e registrato per questo processo.
    private static let pronto: Bool = {
        guard let url = file else { return false }
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }()

    /// Nel pacchetto sta in Resources/Caratteri; in sviluppo si cerca `risorse/Caratteri` salendo dall'eseguibile.
    private static var file: URL? {
        let nome = "Caratteri/BricolageGrotesque.ttf"
        if let url = Bundle.main.resourceURL?.appendingPathComponent(nome), FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        var cartella = Bundle.main.bundleURL
        for _ in 0..<6 {
            let url = cartella.appendingPathComponent("risorse/\(nome)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
            cartella.deleteLastPathComponent()
        }
        return nil
    }

    /// `peso` da 200 a 800, come gli assi del carattere variabile.
    static func titolo(_ misura: CGFloat, peso: CGFloat = 700) -> Font {
        guard pronto else { return .system(size: misura, weight: peso >= 700 ? .bold : .semibold) }
        // Assi: wght, wdth, opsz (i numeri sono le quattro lettere del nome dell'asse).
        let assi: [NSNumber: NSNumber] = [2_003_265_652: NSNumber(value: Double(peso)), 2_003_072_104: 100,
                                          1_869_640_570: NSNumber(value: Double(min(max(misura, 12), 96)))]
        let descrittore = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: famiglia, kCTFontVariationAttribute: assi,
        ] as CFDictionary)
        return Font(CTFontCreateWithFontDescriptor(descrittore, misura, nil))
    }
}

extension Color {
    /// La barra laterale.
    static let sabbia = Color(.sRGB, red: 0xDC / 255, green: 0xCD / 255, blue: 0xB6 / 255)
    /// Il rosso sulle superfici scure, un po' piu' chiaro per leggersi.
    static let brace = Color(.sRGB, red: 0xE8 / 255, green: 0x6A / 255, blue: 0x4C / 255)
    /// Linee sottili su carta.
    static let filo = Color.inchiostro.opacity(0.09)
    /// Testo secondario su carta: abbastanza scuro da leggersi (5,9:1).
    static let grigio = Color(.sRGB, red: 0x6A / 255, green: 0x5E / 255, blue: 0x55 / 255)
}

extension Animation {
    /// Parte veloce e si posa piano.
    static func posa(_ durata: Double = 0.7) -> Animation { .timingCurve(0.16, 1, 0.3, 1, duration: durata) }
}

/// Un tasto disegnato, per dire quale tasto premere.
struct Tasto: View {
    let nome: String
    var scuro = false
    var piccolo = false

    var body: some View {
        Text(verbatim: nome)
            .font(.system(size: piccolo ? 10.5 : 11.5, weight: .semibold))
            .foregroundStyle(scuro ? Color.carta : Color.inchiostro)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(minWidth: piccolo ? 20 : 26, minHeight: piccolo ? 20 : 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(scuro ? Color.carta.opacity(0.14) : .white)
                    .shadow(color: .black.opacity(scuro ? 0 : 0.14), radius: 0.5, y: 1)
            )
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(scuro ? Color.carta.opacity(0.16) : Color.inchiostro.opacity(0.1)))
    }
}

/// Le tre righe del marchio: prima onde di voce larghe quanto la finestra, poi la V.
/// `forma` 0 = onde, 1 = V. `traccia` 0…1 disegna le righe da sinistra. Il centro e la larghezza della V si animano.
struct SegnoVivo: Shape {
    var forma: CGFloat
    var traccia: CGFloat
    var centro: CGPoint
    var larghezza: CGFloat
    /// Fa muovere le onde; non si anima, la porta avanti l'orologio.
    var battito: Double = 0
    /// Quanto sono alte le onde e distanti le righe: 1 per la finestra intera, meno per le strisce piccole.
    var ampiezza: CGFloat = 1

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGPoint.AnimatableData, CGFloat>> {
        get { AnimatablePair(AnimatablePair(forma, traccia), AnimatablePair(centro.animatableData, larghezza)) }
        set {
            forma = newValue.first.first
            traccia = newValue.first.second
            centro.animatableData = newValue.second.first
            larghezza = newValue.second.second
        }
    }

    // Le stesse misure di `SegnoVoce`.
    private static let apertura: CGFloat = 33 * .pi / 180
    private static let cima: CGFloat = -82
    private static let spessore: CGFloat = 17
    private static let larghezzaSegno: CGFloat = 267
    private static let punti = 72

    func path(in rect: CGRect) -> Path {
        let scala = larghezza / Self.larghezzaSegno
        // Il segno va da -82 a +67,5: il suo centro verticale sta a -7,25.
        let origine = CGPoint(x: centro.x, y: centro.y + 7.25 * scala)
        let f = forma * forma * (3 - 2 * forma)
        var disegno = Path()
        for riga in 0..<3 {
            let v = Self.rigaV(riga)
            var linea = Path()
            let ultimi = max(2, Int((CGFloat(Self.punti) * traccia).rounded()))
            for n in 0..<min(ultimi, Self.punti) {
                let u = CGFloat(n) / CGFloat(Self.punti - 1)
                let onda = puntoOnda(riga: riga, u: u, in: rect)
                let segno = CGPoint(x: origine.x + v[n].x * scala, y: origine.y + v[n].y * scala)
                let p = CGPoint(x: onda.x + (segno.x - onda.x) * f, y: onda.y + (segno.y - onda.y) * f)
                if n == 0 { linea.move(to: p) } else { linea.addLine(to: p) }
            }
            let largo = 5 * max(ampiezza, 0.44) + (Self.spessore * scala - 5 * max(ampiezza, 0.44)) * f
            disegno.addPath(linea.strokedPath(StrokeStyle(lineWidth: largo, lineCap: f > 0.5 ? .butt : .round, lineJoin: .round)))
        }
        guard traccia > 0 else { return Path() }
        // Le cime si tagliano in orizzontale, come nel marchio; finche' sono onde il taglio sta fuori dalla finestra.
        let taglio = rect.minY - 40 + (origine.y + Self.cima * scala - rect.minY + 40) * f
        let sotto = Path(CGRect(x: rect.minX - 80, y: taglio, width: rect.width + 160, height: rect.height + 400))
        return Path(disegno.cgPath.intersection(sotto.cgPath, using: .winding))
    }

    private func puntoOnda(riga: Int, u: CGFloat, in rect: CGRect) -> CGPoint {
        let x = rect.minX - 30 + (rect.width + 60) * u
        // La voce: piu' ampia al centro, con tre righe che non vanno mai insieme.
        let involucro = pow(sin(.pi * u), 1.6) * (0.62 + 0.38 * sin(battito * 1.7 + Double(riga) * 2.1))
        let y = centro.y + CGFloat(riga - 1) * 30 * ampiezza
            + 24 * ampiezza * involucro * sin(u * 17 + CGFloat(battito) * 3.4 + CGFloat(riga) * 1.3)
            + 9 * ampiezza * involucro * sin(u * 41 - CGFloat(battito) * 5.1 + CGFloat(riga) * 0.7)
        return CGPoint(x: x, y: y)
    }

    /// I punti di una riga della V, a passo costante, da in alto a sinistra a in alto a destra.
    private static func rigaV(_ riga: Int) -> [CGPoint] { righe[riga] }

    private static let righe: [[CGPoint]] = (0..<3).map { riga in
        let r = 15 + CGFloat(riga) * 22
        let a = apertura
        // Il braccio sale oltre la cima: il taglio orizzontale lo pareggia.
        let braccio = (-cima + r * sin(a)) / cos(a) + 26
        let arco = r * (.pi - 2 * a)
        let totale = braccio * 2 + arco
        return (0..<punti).map { n in
            let s = totale * CGFloat(n) / CGFloat(punti - 1)
            if s < braccio {
                let d = braccio - s
                return CGPoint(x: -r * cos(a) - d * sin(a), y: r * sin(a) - d * cos(a))
            }
            if s < braccio + arco {
                let angolo = (.pi - a) - (s - braccio) / r
                return CGPoint(x: r * cos(angolo), y: r * sin(angolo))
            }
            let d = s - braccio - arco
            return CGPoint(x: r * cos(a) + d * sin(a), y: r * sin(a) - d * cos(a))
        }
    }
}


extension Color {
    /// La colonna degli elenchi: un tono piu' chiaro della sabbia.
    static let sabbiaChiara = Color(.sRGB, red: 0xE6 / 255, green: 0xD9 / 255, blue: 0xC5 / 255)
    private static func rgb(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    private static let persone: [UInt32] = [0x2F6B5E, 0xB07A1E, 0x3F6270, 0x7A4B3A, 0x5F702A]
    private static let personeSuScuro: [UInt32] = [0x6FB3A3, 0xD9A84A, 0x8FB4C4, 0xC99A84, 0xA9BC6A]
    /// Un colore per persona, nell'ordine in cui parla. `suScuro`: la versione che si legge sul riquadro dell'ascolto.
    static func persona(_ n: Int, suScuro: Bool = false) -> Color {
        let tavola = suScuro ? personeSuScuro : persone
        return rgb(tavola[((n % tavola.count) + tavola.count) % tavola.count])
    }
}

/// Una forma d'onda a barre arrotondate. `colore` sceglie il colore di ogni barra; `fatto` (0...1) attenua quelle dopo.
struct Onda: View {
    let livelli: [Float]
    var fatto: Double? = nil
    let colore: (Int) -> Color

    var body: some View {
        Canvas { contesto, misura in
            guard !livelli.isEmpty else { return }
            let passo = misura.width / CGFloat(livelli.count)
            let largo = max(1.5, passo * 0.56)
            for (n, livello) in livelli.enumerated() {
                let alto = max(2, CGFloat(livello) * misura.height)
                let barra = CGRect(x: CGFloat(n) * passo + (passo - largo) / 2, y: (misura.height - alto) / 2, width: largo, height: alto)
                let dopo = fatto.map { Double(n) / Double(livelli.count) > $0 } ?? false
                contesto.fill(Path(roundedRect: barra, cornerRadius: largo / 2), with: .color(colore(n).opacity(dopo ? 0.45 : 1)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Pulsante a capsula: pieno vermiglio per l'azione principale, bianco per le altre.
struct PulsanteCapsula: ButtonStyle {
    var pieno = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(pieno ? Color.white : Color.inchiostro)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(Capsule().fill(pieno ? Color.vermiglio : .white))
            .overlay(Capsule().strokeBorder(Color.inchiostro.opacity(pieno ? 0 : 0.12)))
            .shadow(color: pieno ? Color.vermiglio.opacity(0.3) : .clear, radius: 6, y: 3)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}

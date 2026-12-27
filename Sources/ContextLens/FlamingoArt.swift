import AppKit

/// Ahamingo's mark: a flamingo whose body is a magnifying glass, with a face in the glass. It is drawn
/// on a 100x100 grid with y going down. No SwiftUI and no app code here, so Scripts/make-icon.sh
/// can compile this file on its own.
enum FlamingoArt {
    /// What the glass shows. `clear` is the heavier version for tiny sizes (menu bar, text boxes), with an empty glass.
    enum Face { case smile, think, aha, puzzled, clear }

    struct Colors {
        var body: CGColor
        var beak: CGColor
        /// The eye; nil cuts it out, so what's behind shows through.
        var eye: CGColor?
        var face: CGColor
    }

    static func draw(_ face: Face, _ c: Colors, in g: CGContext) {
        g.saveGState()
        g.setLineCap(.round)
        g.setLineJoin(.round)
        // One layer, so a cut-out eye cuts only the bird, and a see-through colour doesn't show where strokes overlap.
        var c = c
        if c.body.alpha < 1 {
            g.setAlpha(c.body.alpha)
            c.body = c.body.copy(alpha: 1)!; c.beak = c.beak.copy(alpha: 1)!; c.face = c.face.copy(alpha: 1)!
        }
        g.beginTransparencyLayer(auxiliaryInfo: nil)
        if face == .clear { clear(c, g) } else { full(face, c, g) }
        g.endTransparencyLayer()
        g.restoreGState()
    }

    // MARK: The wave

    static let waveTime = 1.9

    /// The bird with a wing of three round feathers, `t` seconds into its wave (nil: standing still). Happy: eyes and smile wide open.
    static func wave(at t: Double?, happy: Bool, _ c: Colors, in g: CGContext) {
        func along(_ keys: [(Double, CGFloat)]) -> CGFloat {
            guard let t, let b = keys.firstIndex(where: { $0.0 >= t }), b > 0 else { return keys.last!.1 }
            let p = (t - keys[b - 1].0) / (keys[b].0 - keys[b - 1].0), s = CGFloat(p * p * (3 - 2 * p))
            return keys[b - 1].1 + (keys[b].1 - keys[b - 1].1) * s
        }
        func turn(_ degrees: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            g.translateBy(x: x, y: y); g.rotate(by: degrees * .pi / 180); g.translateBy(x: -x, y: -y)
        }
        g.saveGState()
        g.setLineCap(.round)
        g.setLineJoin(.round)
        // A hop to start with, from its foot.
        let up = along([(0, 0), (0.24, -7), (0.5, 0)]), tall = along([(0, 1), (0.08, 0.93), (0.26, 1.04), (0.5, 1)])
        g.translateBy(x: 58, y: 96 + up); g.scaleBy(x: 2 - tall, y: tall); g.translateBy(x: -58, y: -96)
        g.beginTransparencyLayer(auxiliaryInfo: nil)
        g.saveGState()
        turn(along([(0, 0), (0.23, -20), (0.48, 20), (0.71, -20), (0.95, 20), (1.18, -20), (1.43, 18), (waveTime, 0)]), 78, 47)
        for d in ["M78 47L87 24", "M78 47L97 30", "M78 47L101 41"] { stroke(d, c.body, 8.5, g) }
        g.restoreGState()
        circle(58, 54, 20, line: c.body, 10, g)
        stroke("M58 76L58 93", c.body, 10, g)
        g.saveGState()
        turn(along([(0, 0), (0.38, -7), (0.76, 5), (1.14, -7), (1.52, 5), (waveTime, 0)]), 42, 44)
        stroke("M38.5 47C33 37 50 32 47 20C46 14 41 12 36 14", c.body, 10, g)
        head(happy ? .aha : .smile, c, g)
        g.restoreGState()
        if happy {
            fill("M47.5 50.5L68.5 50.5C68.5 63 47.5 63 47.5 50.5Z", c.face, g)
            stroke("M47.5 50.5L68.5 50.5C68.5 63 47.5 63 47.5 50.5Z", c.face, 2.5, g)
        } else {
            stroke("M49.5 53.5Q58 63.5 66.5 53.5", c.face, 5.5, g)
        }
        g.endTransparencyLayer()
        g.restoreGState()
    }

    private static func full(_ face: Face, _ c: Colors, _ g: CGContext) {
        circle(58, 54, 20, line: c.body, 10, g)
        stroke("M38.5 47C33 37 50 32 47 20C46 14 41 12 36 14", c.body, 10, g)
        stroke("M58 76L58 95", c.body, 10, g)
        head(face, c, g)

        switch face {
        case .think: for x in [49.5, 58, 66.5] { disc(x, 54, 3, c.face, g) }
        case .aha:
            fill("M47.5 50.5L68.5 50.5C68.5 63 47.5 63 47.5 50.5Z", c.face, g)
            stroke("M47.5 50.5L68.5 50.5C68.5 63 47.5 63 47.5 50.5Z", c.face, 2.5, g)
            stroke("M76 27L81 21M85 38L92 34.5M66 20L68 12.5", c.face, 4.5, g)
        case .puzzled: stroke("M49 57Q53.5 50 58 55Q62.5 60 67 53", c.face, 4.8, g)
        default: stroke("M49.5 53.5Q58 63.5 66.5 53.5", c.face, 5.5, g)
        }
    }

    private static func head(_ face: Face, _ c: Colors, _ g: CGContext) {
        g.saveGState()
        g.translateBy(x: 6.5, y: -14.5)
        g.scaleBy(x: 0.94, y: 0.94)
        fill("M26 27C31 20 41 22 41 32C41 40 35 43 30 45C27 47 26 50 25 53C15 50 13 36 26 27Z", c.body, g)
        fill("M18.3 43C19.3 48.5 21.7 52 25 53C26 50 27 47 30 45C26.5 41.5 21.7 41 18.3 43Z", c.beak, g)
        eye(c.eye, g) { color in
            switch face {
            case .think: stroke("M30 30.5L36 30.5", color, 2.6, g)
            case .aha: stroke("M29.8 31.5Q33 27 36.2 31.5", color, 2.6, g)
            case .puzzled: disc(33, 30.5, 3.4, color, g)
            default: disc(33, 30.5, 2.6, color, g)
            }
        }
        if face == .puzzled { disc(34.3, 31.9, 1.7, c.beak, g) }
        g.restoreGState()
    }

    private static func clear(_ c: Colors, _ g: CGContext) {
        g.translateBy(x: 4, y: 7)
        g.scaleBy(x: 0.93, y: 0.93)
        circle(61, 56, 21, line: c.body, 13, g)
        stroke("M40 47C34 34 50 32 46 18", c.body, 13, g)
        stroke("M61 78L61 93", c.body, 13, g)
        g.saveGState()
        g.translateBy(x: 3, y: -19)
        g.scaleBy(x: 1.02, y: 1.02)
        fill("M22 23C31 13 47 17 47 32C47 43 38 47 32 49C28 51 26 56 25 62C6 56 4 36 22 23Z", c.body, g)
        g.restoreGState()
        eye(c.eye, g) { disc(35, 13.5, 4, $0, g) }
    }

    // MARK: Pieces

    private static func eye(_ color: CGColor?, _ g: CGContext, _ draw: (CGColor) -> Void) {
        g.saveGState()
        if color == nil { g.setBlendMode(.destinationOut) }
        draw(color ?? CGColor(gray: 0, alpha: 1))
        g.restoreGState()
    }

    private static func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: CGColor, _ g: CGContext) {
        g.setFillColor(color)
        g.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, line: CGColor, _ width: CGFloat, _ g: CGContext) {
        g.setStrokeColor(line)
        g.setLineWidth(width)
        g.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    private static func stroke(_ d: String, _ color: CGColor, _ width: CGFloat, _ g: CGContext) {
        g.setStrokeColor(color)
        g.setLineWidth(width)
        g.addPath(path(d))
        g.strokePath()
    }

    private static func fill(_ d: String, _ color: CGColor, _ g: CGContext) {
        g.setFillColor(color)
        g.addPath(path(d))
        g.fillPath()
    }

    /// The few SVG path commands the drawings use: M, L, Q, C and Z, absolute.
    private static func path(_ d: String) -> CGPath {
        let p = CGMutablePath()
        let s = Scanner(string: d)
        s.charactersToBeSkipped = .whitespaces
        func point() -> CGPoint { CGPoint(x: s.scanDouble() ?? 0, y: s.scanDouble() ?? 0) }
        while let command = s.scanCharacter() {
            switch command {
            case "M": p.move(to: point())
            case "L": p.addLine(to: point())
            case "Q": let c = point(); p.addQuadCurve(to: point(), control: c)
            case "C": let a = point(), b = point(); p.addCurve(to: point(), control1: a, control2: b)
            case "Z": p.closeSubpath()
            default: assertionFailure("Unknown path command \(command)")
            }
        }
        return p
    }

    // MARK: Pictures

    /// The menu bar icon: one colour, tinted by macOS for light, dark and highlighted menu bars.
    static func menuBarImage(size: CGFloat = 18) -> NSImage {
        let black = CGColor(gray: 0, alpha: 1)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.scaleBy(x: rect.width / 100, y: rect.height / 100)
            draw(.clear, Colors(body: black, beak: black, eye: nil, face: black), in: g)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Ahamingo"
        return image
    }

    /// The app icon to show in our own windows, drawn here. `NSApp.applicationIconImage` comes from Launch Services,
    /// which can still see a just-replaced bundle as a plain folder (a blue folder showed in the welcome tour).
    static let iconImage: NSImage = NSImage(cgImage: appIcon(pixels: 256), size: NSSize(width: 128, height: 128))

    /// The app icon on Apple's 1024 grid: a white flamingo on coral.
    static func appIcon(pixels: Int) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        func rgb(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: cs, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, a])!
        }
        let g = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let s = CGFloat(pixels) / 1024
        g.translateBy(x: 0, y: CGFloat(pixels))
        g.scaleBy(x: s, y: -s)   // y down, like the drawing

        let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -12 * s), blur: 30 * s, color: rgb(0x2A0D16, 0.32))
        g.addPath(tile); g.setFillColor(rgb(0xEE4568)); g.fillPath()
        g.restoreGState()
        g.saveGState()
        g.addPath(tile); g.clip()
        g.drawLinearGradient(CGGradient(colorsSpace: cs, colors: [rgb(0xFF8068), rgb(0xEE4568)] as CFArray, locations: [0, 1])!,
                             start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
        // At 16 and 32 pixels the smile smudges: the heavier drawing with an empty glass is used there.
        let small = pixels <= 32
        let z: CGFloat = small ? 7.2 : 6.6
        g.translateBy(x: 512 - 51 * z, y: 512 - 53 * z)
        g.scaleBy(x: z, y: z)
        draw(small ? .clear : .smile, Colors(body: rgb(0xFFFFFF), beak: rgb(small ? 0xFFFFFF : 0x2A0D16), eye: rgb(0xF3586A), face: rgb(0xFFD36B)), in: g)
        g.restoreGState()
        return g.makeImage()!
    }
}

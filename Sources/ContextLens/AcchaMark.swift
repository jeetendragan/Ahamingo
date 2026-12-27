import SwiftUI

/// Ahamingo's own mark at text size: the flamingo with a clear glass, in one colour. The four-point sparkle
/// every AI box uses reads as someone else's product.
struct AcchaMark: View {
    var size: CGFloat = 12
    var color: Color = .accentColor
    /// Change it to make the mark hop (one per key typed); 0 never moves it.
    var bounce: Int = 0
    @State private var hop = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Canvas { ctx, box in
            let c = NSColor(color).cgColor
            ctx.withCGContext { g in
                g.scaleBy(x: box.width / 100, y: box.height / 100)
                FlamingoArt.draw(.clear, .init(body: c, beak: c, eye: nil, face: c), in: g)
            }
        }
        .frame(width: size * 1.35, height: size * 1.35)
            .scaleEffect(hop ? 1.18 : 1)
            .offset(y: hop ? -1.2 : 0)
            .onChange(of: bounce) { _, n in
                guard n != 0, !reduceMotion else { return }
                withAnimation(.spring(response: 0.16, dampingFraction: 0.5)) { hop = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { hop = false }
                }
            }
            .accessibilityHidden(true)
    }
}

/// The flamingo in colour with a face in its glass, for welcome, empty and waiting screens. Never inside an answer.
struct FlamingoView: View {
    var face: FlamingoArt.Face = .smile
    var size: CGFloat = 96
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { ctx, box in
            ctx.withCGContext { g in
                g.scaleBy(x: box.width / 100, y: box.height / 100)
                FlamingoArt.draw(face, .init(body: Brand.mark.cgColor, beak: scheme == .dark ? .white : Brand.plum.cgColor,
                                             eye: nil, face: Brand.aha.cgColor), in: g)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The brand's colours.
enum Brand {
    static let mark = NSColor(srgbRed: 0.941, green: 0.290, blue: 0.408, alpha: 1)      // F04A68
    static let plum = NSColor(srgbRed: 0.165, green: 0.051, blue: 0.086, alpha: 1)      // 2A0D16
    static let aha = NSColor(srgbRed: 1, green: 0.710, blue: 0.180, alpha: 1)           // FFB52E
    /// Text, links and buttons: deep flamingo on light, a brighter one on dark, so both stay readable.
    static let accent = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.97, green: 0.42, blue: 0.52, alpha: 1)
            : NSColor(srgbRed: 0.812, green: 0.165, blue: 0.314, alpha: 1)              // CF2A50
    })
}

/// An entity kind's glyph: its SF Symbol, except the generic "sparkle", which is Ahamingo's own mark.
struct KindGlyph: View {
    let symbol: String
    var size: CGFloat
    var weight: Font.Weight = .bold
    var color: Color

    var body: some View {
        if symbol == "sparkle" {
            AcchaMark(size: size * 1.25, color: color)
        } else {
            Image(systemName: symbol).font(.system(size: size, weight: weight)).foregroundStyle(color)
        }
    }
}

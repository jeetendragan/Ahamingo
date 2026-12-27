import AppKit
import SwiftUI

/// A card's three sizes. Every card opens small; the buttons in its header, ⌘↑ and ⌘↓ change it.
enum CardSize: String, CaseIterable {
    case small, medium, full

    var name: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .full: "Almost full screen"
        }
    }
    /// On top of the reader's own zoom.
    var textScale: CGFloat { self == .small ? 1 : self == .medium ? 1.1 : 1.2 }
    var bigger: CardSize? { self == .small ? .medium : self == .medium ? .full : nil }
    var smaller: CardSize? { self == .full ? .medium : self == .medium ? .small : nil }
}

/// The frames for each size. Cocoa coordinates.
enum CardSizes {
    static let small = NSSize(width: 420, height: 560)
    static let medium = NSSize(width: 630, height: 800)
    /// The page left showing around an almost-full card.
    static let border = NSSize(width: 36, height: 28)

    static func full(on screen: NSRect) -> NSRect { screen.insetBy(dx: border.width, dy: border.height) }

    /// The card at another size, growing away from `target` (what you're reading): the edge beside it stays put.
    /// `moved`: you dragged the card, so it stays where you put it rather than looking for a freer place.
    static func resized(_ card: NSRect, to wanted: NSSize, target: NSRect?, screen: NSRect, moved: Bool) -> NSRect {
        let w = min(wanted.width, screen.width), h = min(wanted.height, screen.height)
        func fit(_ r: NSRect) -> NSRect {
            NSRect(x: min(max(r.minX, screen.minX), screen.maxX - r.width), y: min(max(r.minY, screen.minY), screen.maxY - r.height),
                   width: r.width, height: r.height)
        }
        let plain = fit(NSRect(x: card.minX, y: card.maxY - h, width: w, height: h))
        guard let t = target, !t.intersects(card) else { return plain }

        var grown = plain
        if card.minX >= t.maxX {                    // right of the words
            grown = fit(NSRect(x: card.minX, y: card.maxY - h, width: w, height: h))
        } else if card.maxX <= t.minX {             // left
            grown = fit(NSRect(x: card.maxX - w, y: card.maxY - h, width: w, height: h))
        } else if card.maxY <= t.minY {             // below: no taller than the room there
            let room = min(h, card.maxY - screen.minY)
            grown = fit(NSRect(x: card.minX, y: card.maxY - room, width: w, height: room))
        } else {                                    // above
            let room = min(h, screen.maxY - card.minY)
            grown = fit(NSRect(x: card.minX, y: card.minY, width: w, height: room))
        }
        let shrinking = w <= card.width && h <= card.height
        if !grown.intersects(t), shrinking || grown.height >= min(h, 520) { return grown }
        if moved { return grown.intersects(t) ? plain : grown }
        let other = CardPlace.spot(target: t, column: nil, screen: screen, size: NSSize(width: w, height: h), least: 520).frame
        return other.intersects(t) && !grown.intersects(t) ? grown : other
    }
}

/// The three buttons in a card's header.
struct CardSizeControl: View {
    let size: CardSize
    let accent: Color
    let pick: (CardSize) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(CardSize.allCases, id: \.self) { s in
                let glyph: CGSize = s == .small ? .init(width: 6, height: 5) : s == .medium ? .init(width: 9, height: 7.5) : .init(width: 13, height: 9.5)
                Button { pick(s) } label: {
                    RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                        .strokeBorder(s == size ? accent : Color.secondary, lineWidth: 1.3)
                        .frame(width: glyph.width, height: glyph.height)
                        .frame(width: 22, height: 18)
                        .background(Capsule().fill(s == size ? Color.primary.opacity(0.10) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(s == size ? s.name : s.name + (s == size.bigger ? " (⌘↑)" : s == size.smaller ? " (⌘↓)" : ""))
                .accessibilityLabel(s.name)
                .accessibilityAddTraits(s == size ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .fixedSize()
    }
}

/// Dims the screen behind an almost-full card. A click on it goes back to the size before.
final class CardDim: NSPanel {
    private final class Pad: NSView {
        var onClick: () -> Void = {}
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { onClick() }
    }

    init(screen: NSRect, onClick: @escaping () -> Void) {
        super.init(contentRect: screen, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = NSColor.black.withAlphaComponent(0.4)
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let pad = Pad()
        pad.onClick = onClick
        contentView = pad
        setAccessibilityElement(false)
    }
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

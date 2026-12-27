import AppKit

/// What you're reading, as the app in front reports it. Top-left screen coordinates.
struct ReadingSpot: Equatable {
    /// The selected text, when its place is known. Else the pointer stands in for it.
    var selection: CGRect?
    /// The block of text around it: a paragraph as wide as its column, a chat bubble, an editor.
    var column: CGRect?
    var window: CGRect?
}

/// Where a card opens: close to what you selected or pointed at, never on it or the lines around it. In order:
/// the margin beside the text, below, above; and when the screen is too small for those, beside the words themselves.
/// All rects in Cocoa coordinates.
enum CardPlace {
    enum Side: String { case right, left, below, above, beside }
    struct Spot: Equatable {
        var frame: NSRect
        var side: Side
        /// What it was placed around.
        var target: NSRect?
    }

    static let gap: CGFloat = 12
    /// The lines just above and below the words stay readable too: about two of them.
    static let lines: CGFloat = 40
    /// A margin further away than this makes you look away from the words, so below or above wins.
    static let reach: CGFloat = 600

    /// `target`: the selection, or a few letters' worth around the pointer. `others`: cards that are staying.
    /// `least`: how short the card may get to fit below or above.
    static func spot(target: NSRect, column: NSRect?, screen: NSRect, size: NSSize, least: CGFloat, others: [NSRect] = []) -> Spot {
        var t = target.intersection(screen)
        if t.isNull { t = NSRect(x: min(max(target.midX, screen.minX), screen.maxX), y: min(max(target.midY, screen.minY), screen.maxY), width: 0, height: 0) }
        let size = NSSize(width: min(size.width, screen.width), height: min(size.height, screen.height))
        func x(_ v: CGFloat) -> CGFloat { min(max(v, screen.minX), screen.maxX - size.width) }
        // Level with the words, so your eyes only move sideways.
        let level = min(max(t.maxY + lines / 2 - size.height, screen.minY), screen.maxY - size.height)
        func beside(_ left: CGFloat, _ side: Side) -> Spot { Spot(frame: NSRect(x: left, y: level, width: size.width, height: size.height), side: side) }

        var choices: [Spot] = []
        // 1. The margin: next to the whole column, the nearer side first.
        if let c = column?.union(t).intersection(screen), !c.isNull {
            var margins: [(CGFloat, Spot)] = []
            if c.maxX + gap + size.width <= screen.maxX { margins.append((c.maxX - t.maxX, beside(c.maxX + gap, .right))) }
            if c.minX - gap - size.width >= screen.minX { margins.append((t.minX - c.minX, beside(c.minX - gap - size.width, .left))) }
            choices += margins.filter { $0.0 <= reach }.sorted { $0.0 < $1.0 }.map(\.1)
        }
        // 2. Below, then above, at full height; then whichever has more room, a little shorter.
        let under = t.minY - lines - screen.minY, over = screen.maxY - t.maxY - lines
        let left = x(t.width > size.width ? t.minX : t.midX - size.width / 3)
        func below(_ h: CGFloat) -> Spot { Spot(frame: NSRect(x: left, y: t.minY - lines - h, width: size.width, height: h), side: .below) }
        func above(_ h: CGFloat) -> Spot { Spot(frame: NSRect(x: left, y: t.maxY + lines, width: size.width, height: h), side: .above) }
        if under >= size.height { choices.append(below(size.height)) }
        if over >= size.height { choices.append(above(size.height)) }
        let shorter = [(under, below(max(1, min(under, size.height)))), (over, above(max(1, min(over, size.height))))]
            .filter { $0.0 >= least && $0.0 < size.height }.sorted { $0.0 > $1.0 }
        choices += shorter.map(\.1)
        // 3. Beside the words, over the rest of their lines, on the side with more room.
        let sides = [(screen.maxX - t.maxX, beside(t.maxX + gap, .beside)), (t.minX - screen.minX, beside(t.minX - gap - size.width, .beside))]
            .filter { $0.0 >= size.width + gap }.sorted { $0.0 > $1.0 }
        choices += sides.map(\.1)

        func crowded(_ s: Spot) -> Bool {
            others.contains { o in
                let i = o.intersection(s.frame)
                return !i.isNull && i.width * i.height > 0.2 * s.frame.width * s.frame.height
            }
        }
        if let best = choices.first(where: { !crowded($0) }) ?? choices.first { return best }
        // The selection fills the screen: the side away from its middle, where there's the least of it.
        return beside(t.midX < screen.midX ? screen.maxX - size.width : screen.minX, .beside)
    }

    /// Reads the screens and turns what the app reported into a frame. `mouse` in Cocoa coordinates.
    @MainActor static func spot(for reading: ReadingSpot?, mouse: NSPoint, size: NSSize, least: CGFloat, others: [NSRect]) -> Spot {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        func cocoa(_ r: CGRect) -> NSRect { NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height) }
        let clip = reading?.window.map(cocoa)
        func seen(_ r: CGRect?) -> NSRect? {
            guard let r else { return nil }
            let c = clip.map { cocoa(r).intersection($0) } ?? cocoa(r)
            return c.isNull || c.width < 1 || c.height < 1 ? nil : c
        }
        let target = seen(reading?.selection) ?? NSRect(x: mouse.x - 40, y: mouse.y - 10, width: 80, height: 20)
        let mid = NSPoint(x: target.midX, y: target.midY)
        let screen = (NSScreen.screens.first { NSMouseInRect(mid, $0.frame, false) } ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // A column that doesn't reach the words isn't theirs (the selection was made elsewhere than under the pointer).
        let column = seen(reading?.column).flatMap { $0.insetBy(dx: -4, dy: -4).intersects(target) ? $0 : nil }
        var found = spot(target: target, column: column, screen: screen, size: size, least: least, others: others)
        found.target = target
        return found
    }
}

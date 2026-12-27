import AppKit
import Vision

/// Where the edit bar goes: by the selected text, never on it.
enum EditPlace {
    /// What the bar needs besides the edited text: header, chips, box, buttons and a note.
    static let chrome: CGFloat = 215
    static let gap: CGFloat = 8

    struct Spot: Equatable {
        enum Side { case below, above, beside }
        var side: Side
        /// The edge the bar hangs from (its top when below or beside, its bottom when above), and its left edge. Cocoa coordinates.
        var edge: CGFloat, x: CGFloat
        /// How tall the edited text may get before it scrolls, so the bar stays off the selection.
        var textRoom: CGFloat
    }

    /// `anchor`: the selected text. `screen`: the usable part of its screen. Both in Cocoa coordinates.
    static func spot(for anchor: NSRect, in screen: NSRect, width: CGFloat, chars: Int) -> Spot {
        let a = anchor.intersection(screen)
        guard !a.isNull else {   // no idea: the middle of the screen
            return Spot(side: .below, edge: screen.midY + 200, x: screen.midX - width / 2, textRoom: 280)
        }
        // Room for the result, which is usually about as long as the selection.
        let need = chrome + min(280, CGFloat(chars / 60 + 2) * 20)
        let under = a.minY - gap - screen.minY, over = screen.maxY - a.maxY - gap
        func text(_ room: CGFloat) -> CGFloat { max(60, min(280, room - chrome)) }
        let x = max(screen.minX + gap, min(a.minX - 12, screen.maxX - width - gap))
        let below = Spot(side: .below, edge: a.minY - gap, x: x, textRoom: text(under))
        let above = Spot(side: .above, edge: a.maxY + gap, x: x, textRoom: text(over))
        if under >= need { return below }
        if over >= need { return above }
        // Tall selection: next to it.
        for left in [a.maxX + gap, a.minX - gap - width] where left >= screen.minX && left + width <= screen.maxX {
            let top = min(screen.maxY - gap, max(a.maxY, screen.minY + need))
            return Spot(side: .beside, edge: top, x: left, textRoom: text(top - screen.minY))
        }
        return under >= over ? below : above
    }

    /// The selection among the lines read off the screen: the run of lines that covers the most of it, else the one nearest `point`.
    /// Whole lines, since only their height matters. Top-left coordinates.
    static func find(_ selection: String, in lines: [(text: String, box: CGRect)], near point: CGPoint) -> CGRect? {
        let want = letters(selection)
        guard want.count >= 2 else { return nil }
        let grams = Set(shingles(want))
        let head = String(want.prefix(10)), tail = String(want.suffix(10))
        var hits: [(grams: Set<String>, box: CGRect)] = []
        for l in lines {
            let t = letters(l.text)
            guard !t.isEmpty else { continue }
            let mine = shingles(t)
            let common = grams.intersection(mine)
            let inside = !mine.isEmpty && Double(mine.filter(grams.contains).count) / Double(mine.count) >= 0.6   // some letters get misread
            if inside || t.contains(want) || starts(want, atEndOf: t) || starts(t, atEndOf: want) || (want.count > 20 && (t.contains(head) || t.contains(tail))) {
                hits.append((t.contains(want) ? grams : common, l.box))
            }
        }
        hits.sort { $0.box.minY < $1.box.minY }
        // Lines that follow each other, a line or two apart.
        var runs: [(grams: Set<String>, box: CGRect)] = []
        for h in hits {
            if let i = runs.lastIndex(where: { h.box.minY - $0.box.maxY < h.box.height * 2.5 && h.box.minX < $0.box.maxX && h.box.maxX > $0.box.minX }) {
                runs[i].grams.formUnion(h.grams)
                runs[i].box = runs[i].box.union(h.box)
            } else {
                runs.append(h)
            }
        }
        guard let best = runs.map(\.grams.count).max(), Double(best) >= Double(grams.count) * 0.3 else { return nil }
        func distance(_ r: CGRect) -> CGFloat {
            hypot(max(r.minX - point.x, 0, point.x - r.maxX), max(r.minY - point.y, 0, point.y - r.maxY))
        }
        return runs.filter { Double($0.grams.count) >= Double(best) * 0.8 }.min { distance($0.box) < distance($1.box) }?.box
    }

    private static func letters(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// A selection's first or last line often holds other words too: `a` begins where `b` ends.
    private static func starts(_ a: String, atEndOf b: String) -> Bool {
        let n = min(a.count, b.count)
        return n >= 4 && (4...n).contains { b.hasSuffix(a.prefix($0)) }
    }

    private static func shingles(_ s: String) -> [String] {
        let c = Array(s)
        guard c.count > 4 else { return [s] }
        return (0...(c.count - 4)).map { String(c[$0..<($0 + 4)]) }
    }
}

extension ScreenOCR {
    /// Every line with its place on screen (top-left coordinates).
    var placed: [(text: String, box: CGRect)] {
        lines.compactMap { l in
            guard let n = (try? l.candidate.boundingBox(for: l.text.startIndex..<l.text.endIndex))?.boundingBox else { return nil }
            return (l.text, CGRect(x: area.minX + n.minX * area.width, y: area.minY + (1 - n.maxY) * area.height,
                                   width: n.width * area.width, height: n.height * area.height))
        }
    }
}

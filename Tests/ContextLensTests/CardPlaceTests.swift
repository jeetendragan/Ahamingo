import AppKit
import Testing
@testable import ContextLens

struct CardPlaceTests {
    let screen = NSRect(x: 0, y: 0, width: 1512, height: 870)   // a 14" MacBook, without the menu bar and Dock
    let size = NSSize(width: 420, height: 560)

    func spot(_ t: NSRect, _ c: NSRect? = nil, in s: NSRect? = nil, others: [NSRect] = []) -> CardPlace.Spot {
        CardPlace.spot(target: t, column: c, screen: s ?? screen, size: size, least: 400, others: others)
    }

    @Test func usesTheMarginNextToTheText() {
        let article = NSRect(x: 100, y: 0, width: 700, height: 870)
        let s = spot(NSRect(x: 500, y: 430, width: 120, height: 18), article)
        #expect(s.side == .right && s.frame.minX == 812)
        #expect(s.frame.minY < 430 && s.frame.maxY > 448)   // level with the words
        // Two margins: the nearer one.
        let middle = NSRect(x: 450, y: 0, width: 600, height: 870)
        #expect(spot(NSRect(x: 460, y: 430, width: 80, height: 18), middle).side == .left)
        #expect(spot(NSRect(x: 940, y: 430, width: 80, height: 18), middle).side == .right)
    }

    @Test func belowThenAboveWithoutAMargin() {
        let wide = NSRect(x: 0, y: 0, width: 1512, height: 870)
        #expect(spot(NSRect(x: 500, y: 800, width: 120, height: 18), wide).side == .below)
        #expect(spot(NSRect(x: 500, y: 60, width: 120, height: 18), wide).side == .above)
        let mid = spot(NSRect(x: 500, y: 400, width: 120, height: 18), wide)
        #expect(mid.side == .above && mid.frame.height < 560 && mid.frame.height >= 400)   // shorter, but off the text
    }

    @Test func aFarMarginLosesToBelow() {
        let s = spot(NSRect(x: 20, y: 800, width: 80, height: 18), NSRect(x: 0, y: 0, width: 1000, height: 870))
        #expect(s.side == .below)
    }

    @Test func keepsOffACardThatStays() {
        let article = NSRect(x: 450, y: 0, width: 600, height: 870), t = NSRect(x: 940, y: 430, width: 80, height: 18)
        let first = spot(t, article)
        let second = spot(t, article, others: [first.frame])
        #expect(first.side == .right && second.side == .left)
    }

    @Test func neverOnTheWordsOrOffTheScreen() {
        let screens = [screen, NSRect(x: -1920, y: 200, width: 1920, height: 1055), NSRect(x: 0, y: 0, width: 1280, height: 720), NSRect(x: 0, y: 0, width: 2560, height: 1415)]
        for s in screens {
            for column in [nil, NSRect(x: s.minX + 60, y: s.minY, width: 640, height: s.height), s] as [NSRect?] {
                for x in stride(from: s.minX, to: s.maxX - 90, by: 61) {
                    for y in stride(from: s.minY, to: s.maxY - 20, by: 37) {
                        let t = NSRect(x: x, y: y, width: 90, height: 20)
                        let c = column.flatMap { $0.intersects(t) ? $0 : nil }
                        let got = spot(t, c, in: s)
                        #expect(s.insetBy(dx: -0.5, dy: -0.5).contains(got.frame), "\(got) off \(s)")
                        #expect(!got.frame.intersects(t), "\(got) covers \(t) on \(s)")
                        if got.side != .beside, got.side != .left, got.side != .right {
                            #expect(!got.frame.intersects(t.insetBy(dx: 0, dy: -CardPlace.lines + 1)), "\(got) is on the lines around \(t)")
                        }
                    }
                }
            }
        }
    }

    @Test func aSelectionThatFillsTheScreenStillGetsACard() {
        let s = spot(screen.insetBy(dx: 20, dy: 20), screen)
        #expect(screen.contains(s.frame))
    }
}

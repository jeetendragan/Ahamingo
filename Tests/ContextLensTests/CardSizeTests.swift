import AppKit
import SwiftUI
import Testing
@testable import ContextLens

@MainActor @Suite(.serialized) struct CardSizeTests {
    let screen = NSRect(x: 0, y: 0, width: 1512, height: 870)

    @Test func mediumGrowsAwayFromTheWords() {
        let t = NSRect(x: 500, y: 430, width: 120, height: 18)
        let right = NSRect(x: 812, y: 0, width: 420, height: 560)
        let r = CardSizes.resized(right, to: CardSizes.medium, target: t, screen: screen, moved: false)
        #expect(r.minX == 812 && r.width == 630 && !r.intersects(t))
        let t2 = NSRect(x: 900, y: 430, width: 120, height: 18)
        let l = CardSizes.resized(NSRect(x: 250, y: 0, width: 420, height: 560), to: CardSizes.medium, target: t2, screen: screen, moved: false)
        #expect(l.maxX == 670 && l.width == 630 && !l.intersects(t2))
    }

    /// From wherever a small card opens: on screen, and off the words whenever there's a place for a medium card that is.
    @Test func mediumStaysOnScreenAndOffTheWords() {
        for s in [screen, NSRect(x: -1920, y: 200, width: 1920, height: 1055), NSRect(x: 0, y: 0, width: 2560, height: 1415)] {
            for x in stride(from: s.minX, to: s.maxX - 90, by: 83) {
                for y in stride(from: s.minY, to: s.maxY - 20, by: 41) {
                    let t = NSRect(x: x, y: y, width: 90, height: 20)
                    let small = CardPlace.spot(target: t, column: nil, screen: s, size: CardSizes.small, least: 400).frame
                    let m = CardSizes.resized(small, to: CardSizes.medium, target: t, screen: s, moved: false)
                    #expect(s.insetBy(dx: -0.5, dy: -0.5).contains(m), "\(m) off \(s)")
                    #expect(!m.intersects(t), "\(m) covers \(t)")
                }
            }
        }
    }

    @Test func aDraggedCardGrowsWhereItIs() {
        let card = NSRect(x: 300, y: 200, width: 420, height: 560)
        let r = CardSizes.resized(card, to: CardSizes.medium, target: nil, screen: screen, moved: true)
        #expect(r.minX == 300 && screen.contains(r))
    }

    func card() -> LensCard {
        _ = NSApplication.shared
        let c = LensCard(size: CardSizes.small, onClose: { _ in }, onPreview: { _, _, _ in })
        let v = NSScreen.main?.visibleFrame ?? screen
        c.panel.setFrame(NSRect(x: v.minX + 40, y: v.maxY - 600, width: 420, height: 560), display: false)
        return c
    }

    @Test func goingBackReturnsToTheSameSizeAndPlace() {
        let c = card()
        c.vm.draft = "half a question"
        let small = c.panel.frame
        c.setSize(.medium, animate: false)
        let medium = c.panel.frame
        #expect(medium.width > small.width)
        c.setSize(.full, animate: false)
        #expect(c.panel.frame.width > medium.width && c.panel.staysPut && c.panel.dim != nil)
        #expect(c.panel.dim?.isVisible == false)   // the card isn't showing, so neither is the dimming
        c.leaveFull()
        #expect(c.vm.size == .medium && c.panel.dim == nil && !c.panel.staysPut)
        c.setSize(.full, animate: false)
        c.setSize(.small, animate: false)
        #expect(c.panel.frame == small && c.vm.draft == "half a question")
    }

    /// On screen but see-through: the dimming comes and goes with the card and stays under it.
    @Test func theDimmingFollowsTheCard() {
        let c = card()
        c.panel.alphaValue = 0
        c.panel.orderFrontRegardless()
        c.setSize(.full, animate: false)
        let dim = c.panel.dim!
        func isUnder() -> Bool {
            let order = NSWindow.windowNumbers(options: [])?.map(\.intValue) ?? []
            guard let a = order.firstIndex(of: c.panel.windowNumber), let b = order.firstIndex(of: dim.windowNumber) else { return false }
            return a < b
        }
        #expect(dim.isVisible && isUnder())
        FloatingCards.lower([c.panel])
        #expect(dim.level == .normal && isUnder())
        FloatingCards.restore([c.panel])
        #expect(dim.level == .floating && isUnder())
        c.panel.orderOut(nil)
        #expect(!dim.isVisible)
        c.panel.orderFront(nil)
        #expect(dim.isVisible && isUnder())
        c.leaveFull()
        #expect(!dim.isVisible && c.panel.isVisible)
        c.panel.orderOut(nil)
    }

    @Test func doubleClickingTheTopSwitchesSmallAndMedium() {
        let c = card()
        c.vm.turns = CardLayoutTests.cards[0].turns
        c.vm.contextSummary = "Test · “card”"
        c.panel.alphaValue = 0
        c.panel.orderFrontRegardless()
        // Clicks are handled in a run loop of their own: AppKit stops the one it's in, which would end the test run.
        func spin(_ s: Double) { let end = Date().addingTimeInterval(s); while Date() < end { RunLoop.main.run(until: min(end, Date().addingTimeInterval(0.05))) } }
        func doubleClick() {
            let p = NSPoint(x: 60, y: c.panel.frame.height - 22)
            RunLoop.main.perform { MainActor.assumeIsolated {
                for n in 1...2 {
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        c.panel.sendEvent(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: c.panel.windowNumber, context: nil, eventNumber: n, clickCount: n, pressure: 1)!)
                    }
                }
            } }
            spin(0.8)
        }
        spin(0.4)
        let small = c.panel.frame
        doubleClick()
        #expect(c.vm.size == .medium && c.panel.frame.width > small.width)
        doubleClick()
        #expect(c.vm.size == .small && c.panel.frame == small)
        #expect(!c.pinned)
        c.panel.orderOut(nil)
    }

    /// The whole card at each size: the text stays in its column and nothing asks for more room than the panel has.
    @Test(arguments: CardSize.allCases) func drawsAtEverySize(size: CardSize) async throws {
        _ = NSApplication.shared
        GlassBackground.withinWindow = true
        let vm = LensViewModel()
        vm.turns = CardLayoutTests.cards[0].turns
        vm.sources = [Source(url: CardLayoutTests.wiki, title: "Joint embedding")]
        vm.size = size
        let f = size == .small ? CardSizes.small : size == .medium ? CardSizes.medium : NSSize(width: 1368, height: 800)
        let panel = makeCardPanel(size: f, glass: true)
        let host = NSHostingView(rootView: LensView(vm: vm, onClose: {}))
        panel.contentView = host
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFrontRegardless()
        for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50)) }
        #expect(panel.frame.size == f)
        func texts(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(texts) }
        let found = texts(host)
        #expect(!found.isEmpty)
        for t in found {
            let r = t.convert(t.bounds, to: host)
            #expect(r.minX >= 0 && r.maxX <= (size == .full ? f.width - 400 : f.width) && r.width <= 760, "\(r)")
        }
        panel.orderOut(nil)
    }
}

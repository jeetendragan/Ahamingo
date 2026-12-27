import AppKit
import Testing
@testable import ContextLens

@MainActor struct PlaceMapTests {
    let start = MapFrame(latitude: 40, longitude: -74, distance: 2000, latitudePerPoint: 0.0001, longitudePerPoint: 0.0002)

    @Test func zoomKeepsTheSpotUnderThePointer() {
        let at = CGSize(width: 50, height: -30)
        func spot(_ f: MapFrame) -> (Double, Double) { (f.longitude + at.width * f.longitudePerPoint, f.latitude - at.height * f.latitudePerPoint) }
        var f = start
        f.zoom(by: 0.5, at: at)
        #expect(f.distance == 1000)
        #expect(abs(spot(f).0 - spot(start).0) < 1e-9 && abs(spot(f).1 - spot(start).1) < 1e-9)
    }

    @Test func zoomStopsAtItsLimits() {
        var f = start
        for _ in 0..<40 { f.zoom(by: 0.5) }
        #expect(f.distance == MapFrame.distances.lowerBound && !f.canZoomIn && f.canZoomOut)
        for _ in 0..<40 { f.zoom(by: 2) }
        #expect(f.distance == MapFrame.distances.upperBound && f.canZoomIn && !f.canZoomOut)
        #expect(abs(f.latitude - 40) < 1e-9)
    }

    @Test func draggingFollowsTheHandAcrossTheDateLine() {
        var f = start
        f.pan(by: CGSize(width: 100, height: 100))
        #expect(abs(f.longitude - -74.02) < 1e-9 && abs(f.latitude - 40.01) < 1e-9)
        f.longitude = 179.99
        f.pan(by: CGSize(width: -100, height: 0))
        #expect(abs(f.longitude - -179.99) < 1e-6)
    }

    @Test func theMouseAloneZoomsAndMoves() throws {
        let pad = MapMouse.Pad(frame: NSRect(x: 0, y: 0, width: 300, height: 150))
        var zooms: [Double] = [], pans: [CGSize] = []
        pad.onZoom = { f, _, _ in zooms.append(f) }
        pad.onPan = { pans.append($0) }
        for lines in [Int32(1), -1] {
            let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
            pad.scrollWheel(with: try #require(NSEvent(cgEvent: cg)))
        }
        #expect(zooms.count == 2 && zooms[0] < 1 && zooms[1] > 1)
        func mouse(_ t: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        pad.mouseDown(with: mouse(.leftMouseDown, 100, 100))
        pad.mouseDragged(with: mouse(.leftMouseDragged, 110, 95))
        pad.mouseUp(with: mouse(.leftMouseUp, 110, 95))
        #expect(pans == [CGSize(width: 10, height: 5)])
        #expect(pad.acceptsFirstMouse(for: nil))
    }

    @Test func settingsGoesInFrontOfCardsAndTheyFloatAgainAfter() {
        let card = makeCardPanel(size: NSSize(width: 100, height: 100)), full = makeCardPanel(size: NSSize(width: 100, height: 100))
        full.level = .mainMenu + 1
        FloatingCards.lower([card, full])
        FloatingCards.lower([card, full])   // twice in a row: opening Settings also activates the app
        #expect(card.level == .normal && full.level == .normal)
        FloatingCards.restore([card, full])
        #expect(card.level == .floating && full.level == .mainMenu + 1)
        FloatingCards.restore([card, full])
        #expect(card.level == .floating && full.level == .mainMenu + 1)
    }
}

import MapKit
import SwiftUI

/// The part of the world a place card's map shows. Plain numbers, so moving and zooming can be tested.
struct MapFrame: Equatable {
    var latitude: Double
    var longitude: Double
    /// The camera's height in metres: half of it shows half as much.
    var distance: Double
    /// Degrees per point on screen, at this distance.
    var latitudePerPoint: Double
    var longitudePerPoint: Double

    static let distances = 150.0...8_000_000.0

    var canZoomIn: Bool { distance > Self.distances.lowerBound * 1.01 }
    var canZoomOut: Bool { distance < Self.distances.upperBound * 0.99 }
    var center: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    /// Zooms by `factor` (below 1 is closer), keeping the spot at `offset` (points right and down of the middle) where it is.
    mutating func zoom(by factor: Double, at offset: CGSize = .zero) {
        let new = min(max(distance * factor, Self.distances.lowerBound), Self.distances.upperBound)
        let f = new / distance
        move(longitude: offset.width * longitudePerPoint * (1 - f), latitude: -offset.height * latitudePerPoint * (1 - f))
        distance = new
        latitudePerPoint *= f
        longitudePerPoint *= f
    }

    /// Follows the hand: dragging right shows what's to the left.
    mutating func pan(by d: CGSize) {
        move(longitude: -d.width * longitudePerPoint, latitude: d.height * latitudePerPoint)
    }

    private mutating func move(longitude dx: Double, latitude dy: Double) {
        latitude = min(max(latitude + dy, -80), 80)
        longitude = (longitude + dx + 540).truncatingRemainder(dividingBy: 360) - 180
    }
}

/// A place card's map. Buttons, the scroll wheel, a double-click or a pinch zoom it; dragging moves it. We handle the
/// mouse ourselves: MapKit's own handling wants an active app and a trackpad, and cards never activate Ahamingo.
struct PlaceMap: View {
    let name: String
    let coordinate: CLLocationCoordinate2D
    let region: MKCoordinateRegion
    let tint: Color
    @State private var position: MapCameraPosition
    @State private var frame: MapFrame?

    init(name: String, coordinate: CLLocationCoordinate2D, region: MKCoordinateRegion, tint: Color) {
        (self.name, self.coordinate, self.region, self.tint) = (name, coordinate, region, tint)
        _position = State(initialValue: .region(region))
    }

    var body: some View {
        GeometryReader { box in
            Map(position: $position, interactionModes: []) {
                Marker(name, systemImage: "mappin", coordinate: coordinate).tint(tint)
            }
            .onMapCameraChange(frequency: .continuous) { c in
                // Only the first one, for the map's scale. After that we say where the camera goes.
                guard frame == nil, box.size.width > 0, box.size.height > 0 else { return }
                frame = MapFrame(latitude: c.camera.centerCoordinate.latitude, longitude: c.camera.centerCoordinate.longitude,
                                 distance: c.camera.distance,
                                 latitudePerPoint: c.region.span.latitudeDelta / box.size.height,
                                 longitudePerPoint: c.region.span.longitudeDelta / box.size.width)
            }
            .overlay {
                MapMouse(onPan: { d in change { $0.pan(by: d) } },
                         onZoom: { factor, at, smooth in change(smooth) { $0.zoom(by: factor, at: at) } })
            }
            .overlay(alignment: .topTrailing) { buttons.padding(7) }
        }
    }

    private var buttons: some View {
        VStack(spacing: 0) {
            button("plus", "Zoom in", on: frame?.canZoomIn ?? true) { change(true) { $0.zoom(by: 0.5) } }
            Divider().frame(width: 18)
            button("minus", "Zoom out", on: frame?.canZoomOut ?? true) { change(true) { $0.zoom(by: 2) } }
        }
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
    }

    private func button(_ symbol: String, _ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? .primary : .tertiary)
                .frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!on).help(label).accessibilityLabel(label)
    }

    private func change(_ smooth: Bool = false, _ edit: (inout MapFrame) -> Void) {
        guard var f = frame else { return }
        edit(&f)
        frame = f
        let camera = MapCameraPosition.camera(MapCamera(centerCoordinate: f.center, distance: f.distance))
        if smooth { withAnimation(.easeOut(duration: 0.25)) { position = camera } } else { position = camera }
    }
}

/// Lies over the map and turns the mouse into moves and zooms. Works on the first click, with the card in the background.
struct MapMouse: NSViewRepresentable {
    var onPan: (CGSize) -> Void
    /// How much, where (points right and down of the middle), and whether to glide there.
    var onZoom: (Double, CGSize, Bool) -> Void

    func makeNSView(context: Context) -> Pad { update(Pad()) }
    func updateNSView(_ v: Pad, context: Context) { _ = update(v) }
    private func update(_ v: Pad) -> Pad { (v.onPan, v.onZoom) = (onPan, onZoom); return v }

    final class Pad: NSView {
        var onPan: (CGSize) -> Void = { _ in }
        var onZoom: (Double, CGSize, Bool) -> Void = { _, _, _ in }
        private var last: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        private func offset(_ e: NSEvent) -> CGSize {
            let p = convert(e.locationInWindow, from: nil)
            return CGSize(width: p.x - bounds.midX, height: bounds.midY - p.y)
        }

        override func mouseDown(with e: NSEvent) {
            if e.clickCount == 2 { onZoom(0.5, offset(e), true) }
            last = e.locationInWindow
            NSCursor.closedHand.set()
        }

        override func mouseDragged(with e: NSEvent) {
            guard let from = last else { return }
            last = e.locationInWindow
            onPan(CGSize(width: e.locationInWindow.x - from.x, height: from.y - e.locationInWindow.y))
        }

        override func mouseUp(with e: NSEvent) {
            last = nil
            NSCursor.openHand.set()
        }

        /// A mouse wheel zooms at the pointer. A trackpad swipe (it has phases) still scrolls the card; a pinch zooms.
        override func scrollWheel(with e: NSEvent) {
            guard e.phase.isEmpty, e.momentumPhase.isEmpty else { return super.scrollWheel(with: e) }
            guard e.scrollingDeltaY != 0 else { return }
            let steps = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 20 : e.scrollingDeltaY
            onZoom(pow(0.8, max(-3, min(3, steps))), offset(e), false)
        }

        override func magnify(with e: NSEvent) { onZoom(1 / max(0.2, 1 + e.magnification), offset(e), false) }
    }
}

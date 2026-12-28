import AppKit
import SwiftUI

// Two fingers to the left on a chat, in any list of previous chats (ChatList), show a Delete button. Only a click on it
// deletes, and for good; swiping back, scrolling or clicking anywhere else puts it away. The gesture is read from scroll events, so an up-and-down scroll still scrolls the list.

@MainActor
final class SwipeRow: ObservableObject {
    /// The row that's moved, and how far (0 or less).
    @Published private(set) var row: UUID?
    @Published private(set) var x: CGFloat = 0
    /// Resting with Delete showing.
    private(set) var open = false

    static let shows: CGFloat = 74

    enum Phase { case began, moved, ended, cancelled, momentum }
    private enum Way { case unknown, across, other }
    private var way = Way.other
    private var sum = CGSize.zero, start: CGFloat = 0, target: UUID?

    var delete: (UUID) -> Void = { _ in }

    private static var spring: Animation? { Motion.reduced ? nil : .spring(response: 0.28, dampingFraction: 0.9) }

    /// `dx` follows the fingers: less than 0 is to the left. Returns true if the list shouldn't scroll with it.
    func take(_ phase: Phase, dx: CGFloat = 0, dy: CGFloat = 0, over: UUID? = nil) -> Bool {
        switch phase {
        case .began:
            if open, over != row { close() }
            target = over
            start = open && over == row ? x : 0
            sum = .zero
            way = over == nil ? .other : .unknown
            return move(dx, dy)
        case .moved:
            return move(dx, dy)
        case .ended, .cancelled:
            guard way == .across else { return false }
            if phase == .ended, x < -Self.shows / 2 {
                open = true
                withAnimation(Self.spring) { x = -Self.shows }
            } else { close() }
            return true
        case .momentum:
            return way == .across
        }
    }

    private func move(_ dx: CGFloat, _ dy: CGFloat) -> Bool {
        sum.width += dx
        sum.height += dy
        if way == .unknown, max(abs(sum.width), abs(sum.height)) >= 4 {
            // Sideways for sure, and there's something to move: to the left, or back to the right.
            way = abs(sum.width) > abs(sum.height) * 1.5 && (sum.width < 0 || start < 0) ? .across : .other
            if way == .across { row = target } else if open { close() }
        }
        guard way == .across else { return false }
        // Past the button it gives a little and goes no further.
        let to = min(0, start + sum.width), past = max(0, -to - Self.shows)
        x = max(to, -Self.shows) - 18 * past / (past + 60)
        return true
    }

    func finish(_ id: UUID) {
        open = false
        withAnimation(Self.spring) { delete(id) }
        row = nil
        x = 0
    }

    func close() {
        open = false
        withAnimation(Self.spring) { x = 0 }
    }

}

/// Marks where a row is, so a swipe finds the one under the pointer.
private struct RowSpot: NSViewRepresentable {
    let id: UUID
    let spots: SwipeSpots
    final class Spot: NSView {
        var id: UUID?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Spot { let v = Spot(); v.id = id; spots.rows.add(v); return v }
    func updateNSView(_ v: Spot, context: Context) { v.id = id }
}

/// Reads the scroll events over the list.
@MainActor
final class SwipeSpots {
    let rows = NSHashTable<NSView>.weakObjects()
    weak var list: NSView?
    private var monitor: Any?

    func start(_ swipe: SwipeRow) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown]) { [weak self, weak swipe] e in
            MainActor.assumeIsolated {
                guard let self, let swipe else { return false }
                if e.type == .leftMouseDown {
                    // A click outside the open row puts Delete away, and still does what it does there.
                    if swipe.open, !self.rows.allObjects.contains(where: { ($0 as? RowSpot.Spot)?.id == swipe.row && Self.holds($0, e) }) { swipe.close() }
                    return false
                }
                return self.take(e, swipe)
            } ? nil : e
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func take(_ e: NSEvent, _ swipe: SwipeRow) -> Bool {
        guard let list, let w = e.window, w === list.window else { return false }
        let phase: SwipeRow.Phase
        if !e.momentumPhase.isEmpty { phase = .momentum }
        else if e.phase.contains(.began) { phase = .began }
        else if e.phase.contains(.changed) { phase = .moved }
        else if e.phase.contains(.ended) { phase = .ended }
        else if e.phase.contains(.cancelled) { phase = .cancelled }
        else { return false }   // a wheel, or fingers only resting
        // The way the fingers go, whichever way the person has scrolling set.
        let way: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        let hit = phase == .began && Self.holds(list, e) ? rows.allObjects.first { Self.holds($0, e) } : nil
        return swipe.take(phase, dx: e.scrollingDeltaX * way, dy: e.scrollingDeltaY * way,
                          over: (hit as? RowSpot.Spot)?.id)
    }

    private static func holds(_ v: NSView, _ e: NSEvent) -> Bool {
        v.window === e.window && v.bounds.contains(v.convert(e.locationInWindow, from: nil))
    }
}

/// Behind the list: listens while it's on screen.
struct SwipeArea: NSViewRepresentable {
    let swipe: SwipeRow, spots: SwipeSpots
    final class Area: NSView {
        var changed: (Bool) -> Void = { _ in }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); changed(window != nil) }
    }
    func makeNSView(context: Context) -> Area {
        let v = Area()
        spots.list = v
        v.changed = { [spots, swipe] on in on ? spots.start(swipe) : spots.stop() }
        return v
    }
    func updateNSView(_ v: Area, context: Context) {}
    static func dismantleNSView(_ v: Area, coordinator: ()) { v.changed(false) }
}

/// A row that slides left over a Delete button.
struct Swipeable<Row: View>: View {
    let id: UUID
    @ObservedObject var swipe: SwipeRow
    let spots: SwipeSpots
    @ViewBuilder let content: Row

    var body: some View {
        let x = swipe.row == id ? swipe.x : 0
        content
            // A click on a row that's open closes it.
            .overlay { if x < 0 { Color.clear.contentShape(Rectangle()).onTapGesture { swipe.close() } } }
            .offset(x: x)
            .background { RowSpot(id: id, spots: spots) }
            .overlay(alignment: .trailing) {
                if x < 0 {
                    Button { swipe.finish(id) } label: {
                        Text("Delete").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).fixedSize()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                            .background(Color(nsColor: .systemRed))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: max(0, -x - 4))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityAction(named: "Delete") { swipe.finish(id) }
    }
}

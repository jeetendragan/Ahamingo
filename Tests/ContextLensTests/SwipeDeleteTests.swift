import AppKit
import SwiftUI
import Testing
@testable import ContextLens

/// Made-up chats only, in the tests' own folder.
extension SharedChats { @MainActor @Suite struct SwipeDeleteTests {
    init() { _ = NSApplication.shared }

    private func swipe() -> (SwipeRow, () -> [UUID]) {
        let s = SwipeRow()
        final class Box { var ids: [UUID] = [] }
        let b = Box()
        s.delete = { b.ids.append($0) }
        return (s, { b.ids })
    }

    @Test func aSwipeOnlyShowsDeleteHoweverFar() {
        let (s, deleted) = swipe(), id = UUID()
        for far in [60.0, 2000.0] {
            #expect(!s.take(.began, over: id))
            for _ in 0..<10 { _ = s.take(.moved, dx: -far / 10) }
            #expect(s.row == id && s.x < -30 && s.x >= -SwipeRow.shows - 18)
            #expect(s.take(.ended) && s.take(.momentum))
            #expect(s.open && s.x == -SwipeRow.shows && deleted().isEmpty)
            // Swiping back puts it away.
            _ = s.take(.began, over: id)
            _ = s.take(.moved, dx: 60)
            _ = s.take(.ended)
            #expect(!s.open && s.x == 0)
        }
        s.finish(id)
        #expect(deleted() == [id])
    }

    @Test func scrollingStillScrolls() {
        let (s, _) = swipe(), id = UUID()
        _ = s.take(.began, over: id)
        #expect(!s.take(.moved, dx: -3, dy: 12) && !s.take(.moved, dx: -40) && !s.take(.ended) && s.x == 0)
        // To the right there's nothing.
        _ = s.take(.began, over: id)
        #expect(!s.take(.moved, dx: 30) && !s.take(.ended) && s.x == 0)
        // A small nudge falls back.
        _ = s.take(.began, over: id)
        #expect(s.take(.moved, dx: -20) && s.take(.ended) && !s.open && s.x == 0)
        // An open row closes when the list scrolls, or another row is swiped.
        _ = s.take(.began, over: id); _ = s.take(.moved, dx: -80); _ = s.take(.ended)
        #expect(s.open)
        _ = s.take(.began, over: id); _ = s.take(.moved, dy: 20)
        #expect(!s.open && s.x == 0)
    }

    @Test func deletedMeansGone() {
        let store = CardHistory.shared
        var c = HistorySamples.all[1]
        c.id = UUID()
        c.turns[0].question = "Explain this made-up thing"
        store.save(c)
        UserDefaults.standard.set(["Explain this made-up thing", "Another question"], forKey: "askHistory")
        defer { UserDefaults.standard.removeObject(forKey: "askHistory") }
        let file = store.dir.appendingPathComponent(c.id.uuidString + ".json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        store.delete(c.id)
        #expect(!FileManager.default.fileExists(atPath: file.path) && !store.cards.contains { $0.id == c.id })
        #expect(TypingFeel.history == ["Another question"])
        // An answer that finishes later, or a card still open, doesn't bring it back.
        store.save(c)
        #expect(!FileManager.default.fileExists(atPath: file.path) && !store.cards.contains { $0.id == c.id })
    }

    /// Real scroll events through the real lists, in a window off the screen.
    @Test(arguments: [true, false]) func scrollEventsReachTheRow(side: Bool) async throws {
        CardHistory.shared.showOnly(HistorySamples.all)
        let vm = HistoryModel(), s = SwipeRow()
        vm.swipe = s
        let size = side ? NSSize(width: 240, height: 400) : HistoryView.size
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = side
            ? NSHostingView(rootView: AnyView(ChatList(vm: vm, accent: .pink, narrow: true, focus: false, titles: true)))
            : NSHostingView(rootView: AnyView(HistoryView(vm: vm, onClose: {})))
        w.setContentSize(size)
        w.orderFrontRegardless()
        defer { w.orderOut(nil) }
        for _ in 0..<8 { w.contentView?.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50)) }
        func spots(_ v: NSView) -> [NSView] { (String(describing: type(of: v)) == "Spot" ? [v] : []) + v.subviews.flatMap(spots) }
        let row = try #require(w.contentView.map(spots)?.last)
        let at = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        func send(_ phase: Int64, _ dx: Int32) throws {
            let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0))
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(w.windowNumber))
            // Where in the window: only settable through this call.
            typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
            let place = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation"))
            unsafeBitCast(place, to: Place.self)(cg, CGPoint(x: at.x, y: size.height - at.y))
            let e = try #require(NSEvent(cgEvent: cg))
            try #require(e.window === w)
            NSApp.sendEvent(e)
        }
        // This event isn't marked as natural scrolling, so to the right is what fingers to the left give.
        try send(1, 0)
        for _ in 0..<10 { try send(2, 9) }
        try send(4, 0)
        #expect(s.open && s.x == -SwipeRow.shows, "row \(String(describing: s.row)) x \(s.x)")
        #expect(CardHistory.shared.cards.count == 4)
    }

    @Test func theLogForgetsAChat() throws {
        let l = InteractionLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("accha-log-\(UUID().uuidString)"), limit: 50_000_000)
        defer { try? FileManager.default.removeItem(at: l.directory) }
        l.begin()
        let chat = UUID(), menu = UUID(), other = UUID(), later = UUID()
        let shared = Data([1, 2, 3]), own = Data([4, 5, 6])
        l.write("menu", ["options": ["Explain"]], session: menu, screenshot: shared)
        l.write("model", ["menu": menu.uuidString, "response": "secret answer"], session: chat, screenshot: own, at: Date().addingTimeInterval(-86_400))
        l.write("model", ["menu": menu.uuidString, "response": "secret answer"], session: chat, screenshot: own)
        l.write("card_closed", [:], session: chat)
        l.write("model", ["response": "kept, and mentions \"My chat\""], session: other, screenshot: shared)
        l.write("menu", ["options": ["reopen their earlier lookup \"My chat\" and carry on"]], session: later)
        l.write("menu", ["options": ["reopen their earlier lookup \"My chat two\" and carry on"]], session: UUID())
        l.write("event", ["event": "launch"])
        l.forget(chat, title: "My chat")
        l.write("card_closed", ["note": "after"], session: chat)
        l.flush()
        let days = InteractionLog.days(in: l.directory)
        let files = days.map { $0.appendingPathComponent("log.jsonl") }
        let text = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        #expect(text.split(separator: "\n").count == 3)
        #expect(!text.contains("secret") && !text.contains(chat.uuidString) && !text.contains(menu.uuidString) && !text.contains(later.uuidString))
        #expect(text.contains(other.uuidString) && text.contains("My chat two") && text.contains("launch"))
        let pictures = days.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }.filter { $0.hasSuffix(".jpg") }
        #expect(pictures.count == 1)
        for f in files { #expect((try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int) == 0o600) }
    }
}
}

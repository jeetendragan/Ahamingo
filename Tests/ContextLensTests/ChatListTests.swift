import AppKit
import SwiftUI
import Testing
@testable import ContextLens

/// Made-up chats only: nothing is read from or written to the real ones.
extension SharedChats { @MainActor @Suite struct ChatListTests {
    init() {
        _ = NSApplication.shared
        UserDefaults.standard.set(false, forKey: "metricsEnabled")
        UserDefaults.standard.removeObject(forKey: "chatsBeside")
        GlassBackground.withinWindow = true
        CardHistory.shared.showOnly(HistorySamples.all)
    }

    @Test func arrowsStartAtTheTopAndWrap() {
        let m = HistoryModel()
        m.highlighted = -1
        m.move(1); #expect(m.highlighted == 0)
        m.move(-1); #expect(m.highlighted == 3)
        m.query = "jensen"
        #expect(m.highlighted == 0 && m.shown.map(\.title) == ["Jensen Huang"])
        var got: String?
        m.open = { got = $0.title }
        m.pick()
        #expect(got == "Jensen Huang")
    }

    @Test func compactFirstThenBeside() {
        let vm = LensViewModel()
        #expect(!vm.chatsOpen && !vm.chatsBeside)
        vm.toggleChats()
        #expect(vm.chatsOpen && !vm.chatsBeside)
        vm.toggleChats()
        vm.size = .full
        vm.toggleChats()
        #expect(!vm.chatsOpen && vm.chatsBeside)
        #expect(LensViewModel().chatsBeside)   // stays as you left it
        UserDefaults.standard.removeObject(forKey: "chatsBeside")
    }

    @Test func anotherChatInTheSameCardStartsClean() {
        let vm = LensViewModel()
        let client = OllamaClient(model: "none", webSearch: false)
        vm.showReading(ask: true)
        vm.debugSuggest(["What next?"])
        vm.cancel()
        vm.turns = []
        vm.restore(HistorySamples.all[0], client: client)
        let second = HistorySamples.all[3]
        vm.restore(second, client: client)
        #expect(vm.savedID == second.id && vm.turns.count == 1 && vm.suggestions.isEmpty)
        #expect(!vm.choosing && !vm.askShortcut && vm.rating == nil && !vm.feedbackOpen)
    }

    @Test func escapeMakesAFullCardSmallAgain() {
        var closed = false
        let c = LensCard(size: CardSizes.small, onClose: { _ in closed = true }, onPreview: { _, _, _ in })
        c.setSize(.full, animate: false)
        c.leaveFull()
        #expect(!closed && c.vm.size == .small)
    }

    /// The list opened, on real panels: the card keeps its size, and the text keeps to its own column.
    @Test(arguments: CardSize.allCases) func fitsInTheCard(size: CardSize) async throws {
        let vm = LensViewModel()
        vm.turns = CardLayoutTests.cards[0].turns
        vm.size = size
        vm.chatsOpen = size != .full
        vm.chatsBeside = size == .full
        let f = size == .small ? CardSizes.small : size == .medium ? CardSizes.medium : NSSize(width: 1208, height: 720)
        let panel = makeCardPanel(size: f, glass: true)
        let host = NSHostingView(rootView: LensView(vm: vm, onClose: {}))
        panel.contentView = host
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFrontRegardless()
        for _ in 0..<10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50)) }
        #expect(panel.frame.size == f)
        func texts(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(texts) }
        for t in texts(host) where t.textStorage?.string.contains("Joint Embedding") == true {
            let r = t.convert(t.bounds, to: host)
            #expect(r.minX >= (size == .full ? 256 : 0) && r.maxX <= f.width, "\(r)")
        }
        panel.orderOut(nil)
    }
}
}

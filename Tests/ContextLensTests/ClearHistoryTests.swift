import AppKit
import Testing
@testable import ContextLens

/// Made-up chats in the tests' own folder.
extension SharedChats { @MainActor @Suite struct ClearHistoryTests {
    @Test func everythingGoesAndSettingsStay() async throws {
        let store = CardHistory.shared, d = UserDefaults.standard, fm = FileManager.default
        try #require(TestRun.active && store.dir.path.contains("ahamingo-test-"))
        var sites = 0
        let was = (ClearHistory.clearSites, InteractionLog.shared, d.object(forKey: "metricsEnabled"))
        ClearHistory.clearSites = { sites += 1 }
        let log = InteractionLog(directory: fm.temporaryDirectory.appendingPathComponent("accha-log-\(UUID().uuidString)"), limit: 50_000_000)
        log.begin()
        InteractionLog.shared = log
        d.set(true, forKey: "metricsEnabled")
        d.set("kept", forKey: "clearHistoryTest")
        defer {
            ClearHistory.clearSites = was.0
            InteractionLog.shared = was.1
            d.set(was.2, forKey: "metricsEnabled")
            d.removeObject(forKey: "clearHistoryTest")
            try? fm.removeItem(at: log.directory)
        }
        var cards = HistorySamples.all
        for i in cards.indices { cards[i].id = UUID(); store.save(cards[i]) }
        try Data("not a chat any more".utf8).write(to: store.dir.appendingPathComponent("broken.json"))
        d.set(["A past question"], forKey: "askHistory")
        Metrics.shared.record("launch")
        log.write("model", ["response": "left from a chat deleted long ago"], session: UUID(), screenshot: Data([1, 2, 3]))
        log.flush()
        #expect(InteractionLog.size(of: log.directory) > 0 && !Metrics.shared.load().isEmpty)

        await ClearHistory.run()
        #expect(store.cards.isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: store.dir.path).filter { $0.hasSuffix(".json") }.isEmpty)
        #expect(TypingFeel.history.isEmpty && SmartHistory.shared.events.isEmpty && Metrics.shared.load().isEmpty)
        #expect(InteractionLog.size(of: log.directory) == 0 && sites == 1)
        #expect(d.string(forKey: "clearHistoryTest") == "kept")

        // One still open doesn't come back; a new one is kept as usual.
        store.save(cards[0])
        log.write("card_closed", [:], session: cards[0].id)
        log.flush()
        #expect(store.cards.isEmpty && InteractionLog.size(of: log.directory) == 0)
        var new = cards[1]
        new.id = UUID()
        store.save(new)
        #expect(store.cards.map(\.id) == [new.id])
        store.delete(new.id)
    }

    @Test func theQuestionSaysWhatGoes() {
        _ = NSApplication.shared
        let a = ClearHistory.question(chats: 1, log: false)
        #expect(a.informativeText.contains("your 1 chat") && !a.informativeText.contains("interaction log"))
        #expect(a.buttons[0].hasDestructiveAction && a.buttons[0].keyEquivalent.isEmpty && a.buttons[1].title == "Cancel")
        #expect(ClearHistory.question(chats: 38, log: true).informativeText.contains("all 38 chats"))
    }
}
}

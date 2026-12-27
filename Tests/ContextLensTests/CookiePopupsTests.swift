import Foundation
import Testing
@testable import ContextLens

/// Which rules a page gets, and when to stop answering. Real pages: `ContextLens --cookie-test`.
@Suite struct CookiePopupsTests {
    @Test func filesAreThere() {
        #expect(CookiePopups.file("autoconsent.js") != nil)
        #expect(CookiePopups.file("LICENSE") != nil)
        #expect(CookieRules.shared != nil)
    }

    @Test func aPageGetsTheGeneralRulesAndItsOwn() throws {
        let rules = try #require(CookieRules.shared)
        #expect(rules.ownRules(for: "https://www.zr.ru/news").contains("zr.ru"))
        #expect(!rules.ownRules(for: "https://example.com/").contains("zr.ru"))
        let plain = try #require(rules.rules(for: "https://example.com/", mainFrame: true)["r"] as? [[Any]])
        let own = try #require(rules.rules(for: "https://www.zr.ru/news", mainFrame: true)["r"] as? [[Any]])
        #expect(plain.count > 500)
        #expect(own.count > plain.count)
    }

    @Test func framesGetFewRules() throws {
        let rules = try #require(CookieRules.shared)
        let r = try #require(rules.rules(for: "https://ads.example.com/", mainFrame: false)["r"] as? [[Any]])
        #expect(!r.isEmpty && r.count < 100)
    }

    /// Every string a sent rule points at must be sent too, else the rule quietly does nothing.
    @Test func ownRulesKeepTheirStrings() throws {
        let rules = try #require(CookieRules.shared)
        let sent = rules.rules(for: "https://www.zr.ru/news", mainFrame: true)
        let r = try #require(sent["r"] as? [[Any]]), s = try #require(sent["s"] as? [String])
        let rule = try #require(r.first { $0[1] as? String == "zr.ru" })
        let click = try #require((rule[8] as? [[String: Any]])?.first?["c"] as? Int)
        #expect(s[click].contains("Cookie"))
    }

    @Test @MainActor func onlyEverSaysNo() {
        let c = CookiePopups.config(enabled: true)
        #expect(c["autoAction"] as? String == "optOut")
        #expect(c["heuristicMode"] as? String == "reject")
    }

    @Test func stopsWhenASiteKeepsAsking() {
        var g = LoopGuard()
        let t = Date()
        #expect(g.allows("a.com", at: t))
        g.handled("a.com", at: t)
        #expect(g.allows("a.com", at: t))
        g.handled("a.com", at: t.addingTimeInterval(3))
        #expect(!g.allows("a.com", at: t.addingTimeInterval(4)))
        #expect(g.allows("b.com", at: t.addingTimeInterval(4)))
        #expect(g.allows("a.com", at: t.addingTimeInterval(60)))
    }
}

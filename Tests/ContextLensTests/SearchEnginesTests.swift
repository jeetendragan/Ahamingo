import Foundation
import Testing
@testable import ContextLens

/// Web engines turn away a Mac that searches a lot: searches are spread, and one that says no is left alone. No network here.
@Suite struct SearchEnginesTests {
    final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 1_000_000) }

    /// A pretend SearXNG: each engine answers, finds nothing, or fails with words.
    static func server(_ says: [String: String], asked: @escaping ([String]) -> Void = { _ in }) -> ([String]) async throws -> Any {
        { engines in
            asked(engines)
            var results: [[String: Any]] = [], down: [[Any]] = []
            for e in engines {
                switch says[e] {
                case nil: results.append(["title": "From \(e)", "url": "https://example.com/\(e.hashValue)", "content": "text", "engines": [e]])
                case "nothing": break
                case let why?: down.append([e, why])
                }
            }
            return ["results": results, "unresponsive_engines": down] as [String: Any]
        }
    }

    @Test func searchesAreSpread() async throws {
        let s = SearchEngines(defaults: nil)
        var counts: [String: Int] = [:]
        for _ in 0..<30 { _ = try await s.search(Self.server([:]) { $0.forEach { counts[$0, default: 0] += 1 } }) }
        #expect(counts == ["duckduckgo": 20, "google cse": 20, "yahoo": 20])
    }

    @Test func oneThatSaysNoRestsLongerEachTime() async throws {
        let c = Clock(), s = SearchEngines(defaults: nil, now: { c.t })
        var gaps: [Double] = []
        for _ in 0..<7 {
            s.failed("duckduckgo", why: "CAPTCHA")
            let from = c.t
            while !s.next(3).contains("duckduckgo") { c.t += 60 }
            gaps.append(c.t.timeIntervalSince(from) / 60)
        }
        #expect(gaps == [30, 60, 120, 240, 360, 360, 360])
        s.answered("duckduckgo")
        s.failed("duckduckgo", why: "too many requests")
        c.t += 31 * 60
        #expect(s.next(3).contains("duckduckgo"))
    }

    @Test func aRestingEngineIsNeverAsked() async throws {
        let c = Clock(), s = SearchEngines(defaults: nil, now: { c.t })
        s.failed("google cse", why: "too many requests")
        var asked: [String] = []
        for _ in 0..<10 { _ = try await s.search(Self.server([:]) { asked += $0 }) }
        #expect(!asked.contains("google cse") && !asked.isEmpty)
    }

    @Test func theThirdStepsInWhenTwoSayNo() async throws {
        let s = SearchEngines(defaults: nil)
        let hits = try await s.search(Self.server(["duckduckgo": "CAPTCHA", "google cse": "too many requests"]))
        #expect(hits.map(\.title) == ["From yahoo"])
        #expect(s.next(3) == ["yahoo"])
        #expect(s.backAt == nil)
    }

    @Test func allSayingNoIsLimitedAndAsksNobodyUntilThen() async throws {
        let c = Clock(), s = SearchEngines(defaults: nil, now: { c.t })
        let no = Dictionary(uniqueKeysWithValues: SearchEngines.pool.map { ($0, "access denied") })
        await #expect(throws: SearchLimited.self) { _ = try await s.search(Self.server(no)) }
        #expect(s.backAt == c.t + 30 * 60)
        var asked = 0
        await #expect(throws: SearchLimited.self) { _ = try await s.search(Self.server([:]) { _ in asked += 1 }) }
        #expect(asked == 0)
        c.t += 31 * 60
        #expect(try await s.search(Self.server([:])).count == 2)
    }

    @Test func aSlowAnswerIsOnlyAShortRest() async throws {
        let c = Clock(), s = SearchEngines(defaults: nil, now: { c.t })
        for _ in 0..<5 { s.failed("yahoo", why: "timeout"); c.t += 121; #expect(s.next(3).contains("yahoo")) }
    }

    @Test func nothingFoundIsNotLimited() async throws {
        let s = SearchEngines(defaults: nil)
        let none = Dictionary(uniqueKeysWithValues: SearchEngines.pool.map { ($0, "nothing") })
        #expect(try await s.search(Self.server(none)).isEmpty)
        #expect(s.next(3).count == 3)
    }

    @Test func restsSurviveARestart() {
        let name = "search-engines-test-\(UUID())", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        SearchEngines(defaults: d).failed("yahoo", why: "CAPTCHA")
        #expect(SearchEngines(defaults: d).next(3) == ["duckduckgo", "google cse"])
    }

    @Test func testRunsStayOffTheRealSearch() { #expect(SearchProvider.current == .wikipedia) }

    @Test func theNoteComesOffTheAnswerAndStaysInTheText() {
        for n in [SearchNote.wikipedia, SearchNote.nothing] {
            let md = SearchNote.add(n, to: "# Zeiss\n_Company_\n\nMakes _lenses_.")
            #expect(md.contains(n))
            #expect(SearchNote.split(md).note == n)
            #expect(SearchNote.split(md).body == "# Zeiss\n_Company_\n\nMakes _lenses_.")
        }
        #expect(SearchNote.split("Plain").note == nil)
    }
}

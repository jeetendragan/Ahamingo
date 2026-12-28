import Foundation
import Testing
@testable import ContextLens

/// Ratings come from what the model read, never from habit.
struct RatingCheckTests {
    let check = RatingCheck(evidence: [
        .init(url: "https://www.yelp.com/biz/example-new-york", text: "Example, 12 Main St: See 611 reviews, rated 4.0 of 5 on Yelp."),
        .init(url: "https://example-guide.com/a", text: "Google 4.6 (1,475 reviews). Tripadvisor: 4 out of 5. The kitchen opened in 2019."),
        .init(url: "https://www.rottentomatoes.com/m/example", text: "93% Tomatometer 440 Reviews"),
        .init(text: "Shall we go? It has 4.8 on Resy."),
    ])

    @Test(arguments: [
        ("- **Ratings:** Google 4.6 · Yelp 4.0", "- **Ratings:** Google 4.6 · Yelp 4.0"),
        ("- **Ratings:** Google 4.6 · Yelp 4.5", "- **Ratings:** Google 4.6"),
        ("- **Ratings:** Yelp 4.6 · Resy 4.8", "- **Ratings:** Resy 4.8"),   // the 4.6 is Google's
        ("- **Ratings:** Yelp 4.5 (approx.) · Resy", nil),
        ("- **Ratings:** [Yelp 4.0](https://www.yelp.com/biz/example-4.5) · Tripadvisor 4.0/5", "- **Ratings:** [Yelp 4.0](https://www.yelp.com/biz/example-4.5) · Tripadvisor 4.0/5"),
        ("- **Rating:** Rotten Tomatoes 93%, IMDb 8.3", "- **Rating:** Rotten Tomatoes 93%"),
        ("- **Ratings:** Google 4.6 (1,475 reviews)", "- **Ratings:** Google 4.6 (1,475 reviews)"),
        ("- **Known for:** rated 4.9 by nobody", "- **Known for:** rated 4.9 by nobody"),   // not a ratings line
    ])
    func keepsOnlyWhatWasRead(_ line: String, _ want: String?) { #expect(check.checked(line) == want) }

    @Test func dropsALineWithNothingLeft() {
        #expect(check.checked("- **Ratings:** Google 4.9 · Yelp 4.5") == nil)
        #expect(RatingCheck(evidence: []).checked("- **Ratings:** Google 4.4 · Tripadvisor 4.0") == nil)
    }

    /// The same whatever size the pieces arrive in, and a made-up score is never let through on the way.
    @Test(arguments: [1, 2, 3, 7, 500])
    func filtersAStream(_ size: Int) {
        let card = "# Example\n_Restaurant · Pizza_\n\nReviewers love it.\n\n- **Address:** 12 Main St\n- **Ratings:** Google 4.6 · Yelp 4.5\n- **Reservations:** none\n- **Ratings:** IMDb 9.9"
        var f = RatingFilter(check), out = "", rest = Substring(card)
        while !rest.isEmpty { out += f.feed(String(rest.prefix(size))); rest = rest.dropFirst(size); #expect(!out.contains("4.5") && !out.contains("9.9")) }
        out += f.finish()
        #expect(out == "# Example\n_Restaurant · Pizza_\n\nReviewers love it.\n\n- **Address:** 12 Main St\n- **Ratings:** Google 4.6\n- **Reservations:** none\n")
    }
}

/// Old results don't pass for today's.
struct FreshnessTests {
    let now = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 28, hour: 12).date!
    func hit(_ text: String, _ url: String = "https://news.example.com/a", _ published: Date? = nil) -> SearchHit { SearchHit(title: "T", url: url, text: text, published: published) }
    func day(_ h: SearchHit) -> String? { Freshness.date(of: h, now: now).map { ISO8601DateFormatter.string(from: $0, timeZone: .current, formatOptions: [.withFullDate]) } }

    @Test func readsWhenAPageWasPublished() {
        #expect(day(hit("Dec 10, 2026 · The bank raised its rate.")) == "2026-12-10")
        #expect(day(hit("3 November 2025 — The bank cut its rate.")) == "2025-11-03")
        #expect(day(hit("4 days ago · The bank spoke.")) == "2026-12-24")
        #expect(day(hit("The bank spoke.", "https://news.example.com/2025/12/10/bank")) == "2025-12-10")
        #expect(day(hit("x", published: "2026-01-02T10:00:00")) == "2026-01-02")
        #expect(day(hit("x", published: "Wed, 09 Dec 2026 14:03:00 GMT")) == "2026-12-09")
    }
    private func hit(_ text: String, published: String) -> SearchHit { hit(text, "https://news.example.com/a", Freshness.parse(published)) }

    @Test func leavesOtherDatesAlone() {
        for t in ["Born Dec 10, 1950 in Oslo.", "The Dec 10, 2026 · meeting", "Dec 10, 2028 · a date to come", "Dec 10, 2026 was a Thursday."] { #expect(day(hit(t)) == nil, "\(t)") }
    }

    @Test func saysWhichResultsAreOld() {
        let n = Freshness.notes(for: [hit("Dec 10, 2026 · Raised to 4%."), hit("Dec 11, 2025 · Cut to 3.6%."), hit("Cut to 3.6%."), hit("The bank.", "https://en.wikipedia.org/wiki/Bank")], now: now)
        #expect(n.each == ["\n(Published 18 days ago.)", "\n(Published over a year ago.)", "\n(No date given: it may be old.)", ""])
        #expect(n.rule.contains("most recently published"))
    }

    @Test func staysQuietWithoutAMix() {
        #expect(Freshness.notes(for: [hit("A bank."), hit("Its rate.")], now: now) == (["", ""], ""))
        #expect(Freshness.notes(for: [hit("Dec 10, 2026 · A"), hit("Dec 12, 2026 · B")], now: now).rule.isEmpty)
        #expect(Freshness.notes(for: [hit("Dec 10, 2020 · A"), hit("B")], now: now).rule.isEmpty)   // nothing newer to go by
    }
}

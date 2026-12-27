import Testing
@testable import ContextLens

/// Links in a card are checked against the pages the search returned, and site names are linked when the model links nothing.
@Suite struct SourceLinksTests {
    let pool = [
        Source(url: "https://www.pbs.org/pov/films/whilewewatched/", title: "While We Watched | POV | PBS"),
        Source(url: "https://www.pbssocal.org/shows/pov/episodes/while-we-watched", title: "While We Watched | PBS SoCal"),
        Source(url: "https://vpm.org/watch/pov", title: "POV - VPM"),
        Source(url: "https://en.wikipedia.org/wiki/Jensen_Huang", title: "Jensen Huang - Wikipedia"),
    ]

    func urls(_ s: String) -> [String] { SourceLinks.extract(from: s).map(\.url.absoluteString) }

    @Test func numberedLinksPointAtTheirResult() {
        let out = SourceLinks.resolve("Airs on [PBS SoCal](2) and [VPM][3].", pool: pool)
        #expect(urls(out) == [pool[1].url, pool[2].url])
    }

    @Test func linksOutsideTheResultsBecomePlainText() {
        let out = SourceLinks.resolve("See [fake](https://made.up/x), [bad](9) and [PBS](https://www.pbs.org/pov/films/whilewewatched).", pool: pool)
        #expect(urls(out) == [pool[0].url])
        #expect(out.contains("See fake, bad and"))
    }

    @Test func sameSiteAddressMapsToThePageFound() {
        #expect(SourceLinks.match("https://www.pbs.org/pov/films/whilewewatched/details", in: pool) == pool[0].url)
        #expect(SourceLinks.match("http://vpm.org/watch/pov/", in: pool) == pool[2].url)
    }

    @Test func headingNeverLinksAndMarkersGo() {
        let out = SourceLinks.resolve("# [While We Watched](1)\nA film [1] about news [2, 3].", pool: pool)
        #expect(out.hasPrefix("# While We Watched\n"))
        #expect(out.contains("A film about news."))
    }

    @Test func fallbackLinksSiteNamesAndAddresses() {
        let out = SourceLinks.resolve("Watch on PBS.org, PBS SoCal or VPM, or visit pbs.org/pov/films/whilewewatched/.", pool: pool)
        let labels = SourceLinks.extract(from: out).map(\.label)
        #expect(labels.contains("PBS.org"))
        #expect(labels.contains("PBS SoCal"))
        #expect(labels.contains("VPM"))
        #expect(labels.contains("pbs.org/pov/films/whilewewatched/"))
    }

    @Test func fallbackLinksAPageSubject() {
        let out = SourceLinks.resolve("# Jensen Huang\n_Person · CEO_\nJensen Huang co-founded Nvidia.\n- **Role:** CEO", pool: pool)
        #expect(out.contains("[Jensen Huang](\(pool[3].url)) co-founded"))
        #expect(out.hasPrefix("# Jensen Huang\n"))
    }

    @Test func noFallbackWhileStreamingAndPartialLinksHide() {
        let out = SourceLinks.resolve("On [PBS SoCal](2) and [VP", pool: pool, streaming: true)
        #expect(out == "On [PBS SoCal](\(pool[1].url)) and VP")
        #expect(urls(SourceLinks.resolve("Watch on VPM", pool: pool, streaming: true)).isEmpty)
    }

    @Test func plainDropsLinks() {
        #expect(SourceLinks.plain("On [PBS SoCal](https://x.org) and [VPM][3].") == "On PBS SoCal and VPM.")
    }

    @Test func atMostFiveLinks() {
        let s = (1...4).map { "[w\($0)](\($0))" }.joined(separator: " ") + " " + (1...4).map { "[v\($0)](\($0))" }.joined(separator: " ")
        #expect(urls(SourceLinks.resolve(s, pool: pool)).count == SourceLinks.maxLinks)
    }
}

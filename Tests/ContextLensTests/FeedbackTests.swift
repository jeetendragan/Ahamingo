import Foundation
import Testing
@testable import ContextLens

/// What came of the thumbs feedback: names you can hear, places with a map and pictures, ratings, and tidier answers.
struct FeedbackTests {
    let pool = [Source(url: "https://en.wikipedia.org/wiki/Zolt%C3%A1n_M%C3%A1ga", title: "Zoltán Mága - Wikipedia"),
                Source(url: "https://www.magazoltan.com/en/bio", title: "Bio"),
                Source(url: "https://www.youtube.com/@magazoltan", title: "YouTube")]

    @Test func numberAndAddressTogetherStillLink() {
        let md = "A [Hungarian violinist]([3](https://www.youtube.com/@magazoltan)) from [Romani musicians]([1]) and [here]([9](https://evil.example))."
        let out = SourceLinks.resolve(md, pool: pool)
        #expect(out.contains("[Hungarian violinist](https://www.youtube.com/@magazoltan)"))
        #expect(out.contains("[Romani musicians](https://en.wikipedia.org/wiki/Zolt%C3%A1n_M%C3%A1ga)"))
        #expect(!out.contains("evil"))
        #expect(!out.contains("(["))
        let two = SourceLinks.resolve("Plays at the [Liszt Academy](2, 3) often.", pool: pool)
        #expect(two == "Plays at the [Liszt Academy](https://www.magazoltan.com/en/bio) often.")
    }

    @Test func bareMarkersGo() {
        let out = SourceLinks.resolve("- **Address:** 158 Bleecker St [3].\nOpen tonight [2, 1].", pool: pool)
        #expect(!out.contains("[3]") && !out.contains("[2, 1]"))
    }

    @Test func latexBecomesText() {
        #expect(MathText.tidy("It runs in $O(n)$ [3].") == "It runs in O(n) [3].")
        #expect(MathText.tidy("Sorting is $O(n \\log n)$, the naive way $O(n^2)$.") == "Sorting is O(n log n), the naive way O(n²).")
        #expect(MathText.tidy("$$\\frac{a}{b} \\times 2$$") == "a/b × 2")
        #expect(MathText.tidy("Tickets cost $5 and $10 at the door.") == "Tickets cost $5 and $10 at the door.")
        #expect(MathText.tidy("From $20-$30 a drink") == "From $20-$30 a drink")
        #expect(MathText.tidy("\\(2^{k+1}\\) steps") == "2ᵏ⁺¹ steps")
    }

    @Test func sayItParses() {
        let p = Pronunciation("MAH-gah ZOHL-tahn (Hungarian: Mága Zoltán)")
        #expect(p.respelling == "MAH-gah ZOHL-tahn" && p.language == "Hungarian" && p.native == "Mága Zoltán")
        let q = Pronunciation("“shuh-VAHN” (French)")
        #expect(q.respelling == "shuh-VAHN" && q.language == "French" && q.native == nil)
        #expect(Pronunciation.isLabel("Say it") && Pronunciation.isLabel("Pronunciation") && !Pronunciation.isLabel("Role"))
    }

    @Test func sayItAfterAnAnswerIsARow() {
        let c = CardContent("Zoltán Mága is a Hungarian violinist.\n\n**Say it:** MAH-gah ZOHL-tahn (Hungarian: Mága Zoltán)")
        #expect(c.body.contains { $0.hasPrefix("**Say it:**") })
    }

    @Test func ratingsBecomeChips() {
        let c = RatingChips.parse("Google 4.6 · Yelp 4.3 (1,204 reviews) · [Tripadvisor 4.5](https://www.tripadvisor.com/x)")
        #expect(c.map(\.site) == ["Google", "Yelp", "Tripadvisor"])
        #expect(c.map(\.score) == ["4.6", "4.3 (1,204 reviews)", "4.5"])
        #expect(c[2].url?.host == "www.tripadvisor.com")
        #expect(RatingChips.parse("IMDb 7.8/10 · Rotten Tomatoes 92% · Metacritic 81").map(\.score) == ["7.8/10", "92%", "81"])
        #expect(RatingChips.parse("Highly rated").count == 1)
        #expect(RatingChips.parse("Rotten Tomatoes 97% · IMDb (varies)").map(\.site) == ["Rotten Tomatoes"])   // stays a plain row
    }

    @Test func placeSubject() {
        let s = Places.subject(of: CardContent("""
            # Mace
            _Cocktail Bar · Spice-inspired bar in Greenwich Village_
            A bar.
            - **Location:** [35 West 8th Street](https://macenewyork.com), located in the West Village area
            """))
        #expect(s?.name == "Mace" && s?.address == "35 West 8th Street" && s?.query == "Mace, 35 West 8th Street")
        let noAddress = Places.subject(of: CardContent("# Louvre\n_Museum · Art museum in Paris_\nBig."))
        #expect(noAddress?.query == "Louvre, Paris")
        #expect(Places.subject(of: CardContent("# Jensen Huang\n_Person · CEO of Nvidia_\nRuns Nvidia.")) == nil)
        #expect(EntityKind.from(type: "Museum").isPlace && EntityKind.from(type: "Cocktail Bar").isPlace && !EntityKind.from(type: "Person").isPlace)
    }

    @Test func pagePicture() {
        let base = URL(string: "https://www.example.com/bar/")!
        #expect(Places.metaImage(in: #"<head><meta property="og:image" content="/img/room.jpg"></head>"#, base: base)?.absoluteString
                == "https://www.example.com/img/room.jpg")
        #expect(Places.metaImage(in: #"<meta content="https://cdn.example.com/a.jpg?w=1&amp;h=2" name="twitter:image">"#, base: base)?.absoluteString
                == "https://cdn.example.com/a.jpg?w=1&h=2")
        #expect(Places.metaImage(in: #"<meta property="og:image" content="https://example.com/logo-dark.png">"#, base: base) == nil)
        #expect(Places.metaImage(in: #"<meta property="og:image" content="http://example.com/a.jpg">"#, base: base) == nil)
    }
}

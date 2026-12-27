import AppKit
import Testing
@testable import ContextLens

/// Which page a card's photo may come from. No network: the pages are written out here.
@Suite struct PersonPhotoTests {
    private func page(_ title: String, _ intro: String) -> PersonPhotos.Page {
        .init(title: title, url: URL(string: "https://en.wikipedia.org/wiki/" + title.replacingOccurrences(of: " ", with: "_"))!, intro: intro, item: "Q1", thumbnail: nil)
    }

    private let ruth = "# Ruth Porat\n_Executive · President and Chief Investment Officer of Alphabet and Google_\nShe oversees GV and CapitalG."

    @Test @MainActor func executivesArePeople() {
        for t in ["Person", "Executive", "Tech executive", "Business Executive", "Physicist", "CEO"] { #expect(EntityKind.from(type: t).isPerson, "\(t)") }
        for t in ["Executive order", "Company", "Concept", "Media player", "Job title", "Venture fund", "Product"] { #expect(!EntityKind.from(type: t).isPerson, "\(t)") }
    }

    @Test @MainActor func onlyCardsAboutOnePerson() {
        #expect(PersonPhotos.subject(of: CardContent(ruth)) == "Ruth Porat")
        #expect(PersonPhotos.subject(of: CardContent("# Huang and Su\n_People · Chip CEOs_\nBoth.")) == nil)
        #expect(PersonPhotos.subject(of: CardContent("# Nvidia\n_Company · Chips_\nMakes GPUs.")) == nil)
        #expect(PersonPhotos.subject(of: CardContent("Just an answer.")) == nil)
    }

    @Test func names() {
        #expect(PersonPhotos.sameName("Dr. Fei-Fei Li", "Fei-Fei Li"))
        #expect(PersonPhotos.sameName("Beyoncé", "Beyonce"))
        #expect(PersonPhotos.sameName("John Smith", "John Smith (explorer)"))
        #expect(PersonPhotos.sameName("George Bush", "George W. Bush"))
        #expect(!PersonPhotos.sameName("Ruth Porat", "Marc Porat"))
        #expect(!PersonPhotos.sameName("Ruth", "Ruth Porat"))
        #expect(!PersonPhotos.sameName("John Lennon", "Murder of John Lennon"))
        #expect(!PersonPhotos.sameName("Martin Luther King Jr.", "Martin Luther King Sr."))
    }

    @Test func theRightPage() {
        let wiki = page("Ruth Porat", "Ruth Porat is a business executive who is the president of Alphabet and its subsidiary Google.")
        #expect(PersonPhotos.choose([page("Alphabet Inc.", "Alphabet Google"), wiki], name: "Ruth Porat", card: ruth, known: []) == wiki)
        let jensen = page("Jensen Huang", "Jensen Huang is a Taiwanese and American business executive, the co-founder and CEO of Nvidia.")
        #expect(PersonPhotos.choose([jensen], name: "Jensen Huang", card: "# Jensen Huang\n_Person · CEO of Nvidia_\nRuns a chip company.", known: []) == jensen)
    }

    @Test func notSomeoneWithTheSameName() {
        let explorer = page("John Smith (explorer)", "John Smith was an English soldier and explorer who helped found Jamestown, Virginia. He died in London.")
        let card = "# John Smith\n_Person · Engineering manager at Stripe, London_\nHe leads Payments and worked at Google."
        #expect(PersonPhotos.choose([explorer], name: "John Smith", card: card, known: []) == nil)
        // Also when the search happened to return that page.
        #expect(PersonPhotos.choose([explorer], name: "John Smith", card: card, known: [explorer.url.absoluteString]) == nil)
        let both = [page("George H. W. Bush", "41st president, Yale, Texas, Reagan's vice president."), page("George W. Bush", "43rd president, owner of the Texas Rangers, governor of Texas, Iraq war.")]
        #expect(PersonPhotos.choose(both, name: "George Bush", card: "# George Bush\n_Politician · 43rd president_\nGovernor of Texas who began the Iraq war and owned the Rangers.", known: [])?.title == "George W. Bush")
    }

    @Test func wikiTitles() {
        #expect(PersonPhotos.wikiTitle("https://en.wikipedia.org/wiki/Anya_Taylor-Joy#Career") == "Anya Taylor-Joy")
        #expect(PersonPhotos.wikiTitle("https://www.imdb.com/name/nm5896355/") == nil)
    }

    @Test func pictures() {
        #expect(PersonPhotos.isPortrait("RuthPorat2016_(cropped).jpg"))
        #expect(!PersonPhotos.isPortrait("Someone_signature.png") && !PersonPhotos.isPortrait("Logo.svg") && !PersonPhotos.isPortrait(""))
        #expect(PersonPhotos.isWikimedia(URL(string: "https://upload.wikimedia.org/a.jpg")!))
        #expect(!PersonPhotos.isWikimedia(URL(string: "https://evil.example/wikimedia.org.jpg")!))
        // The crop stays inside the picture, around the face.
        let size = CGSize(width: 330, height: 440)
        for face in [nil, CGRect(x: 0.3, y: 0.6, width: 0.4, height: 0.3), CGRect(x: 0.85, y: 0.9, width: 0.1, height: 0.08)] as [CGRect?] {
            let s = PersonPhotos.square(in: size, face: face)
            #expect(CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(s) && abs(s.width - s.height) <= 1)
        }
    }
}

import Foundation
import Testing
@testable import ContextLens

/// A local model's extra steps: what it may choose, what a page can't make it do, and how a page is read.
struct SearchStepsTests {
    @Test func choices() {
        #expect(SearchSteps.parse("READ 1", results: 5) == .read(1))
        #expect(SearchSteps.parse("**READ [2]**", results: 5) == .read(2))
        #expect(SearchSteps.parse("READ 9", results: 5) == .answer)
        #expect(SearchSteps.parse("SEARCH: Brightway 12 W Main St hours", results: 5) == .search("Brightway 12 W Main St hours"))
        #expect(SearchSteps.parse("ANSWER", results: 5) == .answer)
        #expect(SearchSteps.parse("I think the answer is 9 am", results: 5) == .answer)
    }

    @Test func aSearchOnlyUsesWordsTheUserOrTheWebGave() {
        let known = "when does the corner pharmacy at main and 2nd open Brightway 12 W MAIN ST store hours"
        #expect(SearchSteps.allowedQuery("Brightway 12 W Main St store hours", known: known))
        // Words that are only on the screen (an email, a name) can't leave in a search a page asked for.
        #expect(!SearchSteps.allowedQuery("Brightway hours robin secret-project", known: known))
    }

    @Test func whatTheUserTyped() {
        let chat: [[String: Any]] = [
            ["role": "user", "content": "I have a question about what I'm pointing at. It's at the end.\n\nNearby text: private notes\n\nMy question: when does it open\n\nAnswer that question"],
            ["role": "assistant", "content": "It opens at 9."],
            ["role": "user", "content": "and the pharmacy?"],
        ]
        let t = OllamaClient.typed(chat)
        #expect(t.contains("when does it open") && t.contains("and the pharmacy?") && !t.contains("private notes"))
    }

    @Test func onlyPublicPages() {
        #expect(PageReader.isPublic(URL(string: "https://www.example.com/locator/x")!))
        for u in ["http://localhost:8917/", "http://127.0.0.1/", "http://192.168.1.4/admin", "https://printer.local/", "file:///etc/hosts",
                  "http://10.0.0.1/", "http://[::1]/", "https://user@example.com/"] {
            #expect(!PageReader.isPublic(URL(string: u)!), "\(u)")
        }
    }

    @Test func storeAndPharmacyHoursStayApart() {
        let html = """
            <html><head><title>Store</title><script type="application/ld+json">{"@type":"Store","name":"Corner Store","address":{"streetAddress":"12 W MAIN ST","addressLocality":"Springfield"},
            "openingHoursSpecification":[{"dayOfWeek":"Wed Mar 4","opens":"07:00","closes":"23:00"}],
            "department":[{"@type":"Pharmacy","name":"Brightway Pharmacy","OpeningHoursSpecification":[{"dayOfWeek":"Wed Mar 4","opens":"09:00","closes":"19:00"},{"dayOfWeek":"Sun Mar 8","opens":"00:00","closes":"00:00"}]}]}</script>
            <script>
            window.__STATE__ = {"lots": "of json"};
            </script></head><body><div>Store hours</div><div>8 am - 6 pm</div><p>Fish &amp; chips &#8212; ok</p></body></html>
            """
        let t = PageReader.text(html: html)
        #expect(t.contains("Facts: Corner Store (Store) hours: Wed Mar 4 07:00–23:00"))
        #expect(t.contains("Brightway Pharmacy (Pharmacy) hours: Wed Mar 4 09:00–19:00; Sun Mar 8 closed"))
        #expect(t.contains("Corner Store (Store) address: 12 W MAIN ST, Springfield"))
        #expect(!t.contains("__STATE__"))
        #expect(t.contains("Fish & chips — ok"))
    }

    @Test func theRelevantPart() {
        let filler = (0..<300).map { "Line \($0) about gift cards and coupons" }.joined(separator: "\n")
        let page = filler + "\nPharmacy hours\nMonday - Wednesday 9 am - 7 pm\n" + filler
        let part = PageReader.relevant(page, to: "when does the pharmacy open tomorrow", limit: 600)
        #expect(part.contains("Monday - Wednesday 9 am - 7 pm") && part.count <= 700)
    }

    @Test func invisibleTextGoes() {
        #expect(PageReader.visible("ok\u{200B}\u{2066}go") == "okgo")
    }

    @Test func theDateIsInEveryPrompt() {
        #expect(Prompt.general.contains(Prompt.today.prefix(20)))
        #expect(Prompt.system.contains("Today is "))
        // The version stays the same from one day to the next.
        #expect(PromptVersion.of(Prompt.general) == PromptVersion.of(Prompt.general.replacingOccurrences(of: Prompt.today, with: "Today is Friday 2027-01-01, and it's 09:00 where the user is (Europe/Paris).")))
    }
}

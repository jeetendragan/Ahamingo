import Foundation
import Testing
@testable import ContextLens

@MainActor @Suite struct CardHistoryTests {
    @Test func titlesGistAndSearch() {
        let s = HistorySamples.all
        #expect(s[0].title == "Nvidia Rubin")
        #expect(s[0].kind == "product")
        #expect(s[0].gist.hasPrefix("Nvidia's GPU platform"))
        #expect(s[1].title == "Explain this simply, with an example")
        #expect(s[2].title.hasPrefix("Translation: “Kann jemand"))
        #expect(s[0].matches("hbm4"))
        #expect(s[0].matches("rubin verge"))
        #expect(!s[0].matches("jensen"))
    }

    @Test func reopenedCardKeepsItsIdAndBuildsHistory() {
        let saved = HistorySamples.all[0]
        let vm = LensViewModel()
        vm.restore(saved, client: OllamaClient(model: "none", webSearch: false))
        #expect(vm.turns.count == 2)
        #expect(vm.savedID == saved.id)
        let again = vm.snapshot()
        #expect(again?.id == saved.id)
        #expect(again?.turns == saved.turns)
        #expect(again?.app == "Safari")
        #expect(again?.url == saved.url)
    }

    @Test func roundTripsAsJSON() throws {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let c = HistorySamples.all[2]
        let back = try d.decode(SavedCard.self, from: e.encode(c))
        #expect(back.turns == c.turns)
        #expect(back.subject == c.subject)
    }
}

import Foundation
import Testing
@testable import ContextLens

extension SharedChats { @MainActor @Suite struct SmartCodeTests {
    @Test func spotsCode() {
        #expect(CodeSniff.language("def navigate(self, path: str, ptr: int ==> 0):") == "Python")
        #expect(CodeSniff.language("const x = items.map(i => i.id);") == "JavaScript")
        #expect(CodeSniff.language("func load() -> [String] {\n    return []\n}") == "Swift")
        #expect(CodeSniff.language("self.children = []", inCodePlace: true) == "Python")
    }

    @Test func proseIsNotCode() {
        #expect(CodeSniff.language("we was planning to launch the feature in september but the design review took longer") == nil)
        #expect(CodeSniff.language("Let me know if Friday works (or Monday).") == nil)
        #expect(CodeSniff.language("Return the form by Monday: it's due then.") == nil)
    }

    @Test func editableCodeGetsCodeActionsNotSpelling() {
        var c = SmartCues()
        c.selection = "def navigate(self, path: str, ptr: int ==> 0):"; c.editable = true; c.code = "Python"
        let keys = SmartGuess.candidates(c).sorted { $0.score > $1.score }.map(\.action.key)
        #expect(keys.first == "code:fix")
        #expect(!keys.contains { $0.hasPrefix("edit:") })
        #expect(keys.contains("code:review") && keys.contains("code:complete"))
    }

    @Test func lateVerdictStillReordersWhenUntouched() {
        let vm = SmartMenuModel(cues: SmartCues(), actions: [.explain, .summarizeView, .editOwn], earlier: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(2.2))
        vm.apply(SmartVerdict(order: ["edit_own", "explain"]), by: "test")
        #expect(vm.rows.map(\.id) == ["edit_own", "explain", "sum_view"])
    }

    @Test func choosingFreezesTheOrder() {
        let vm = SmartMenuModel(cues: SmartCues(), actions: [.explain, .summarizeView, .editOwn], earlier: nil)
        vm.move(1)
        vm.apply(SmartVerdict(order: ["edit_own"]), by: "test")
        #expect(vm.rows.map(\.id) == ["explain", "sum_view", "edit_own"])
        #expect(vm.rows[2].likely)
    }

    @Test func relatedLookupsOnTheSamePage() {
        let store = CardHistory.shared
        store.showOnly(HistorySamples.all)
        var c = SmartCues()
        c.url = "https://www.theverge.com/nvidia-rubin"; c.app = "Safari"; c.word = "Rubin"
        let r = store.related(to: c)
        #expect(r.first?.0.title == "Nvidia Rubin")
        #expect(SmartGuess.resume(r).first.map { if case .resume = $0.action { true } else { false } } == true)
        var other = SmartCues()
        other.url = "https://example.com"; other.app = "Notes"; other.word = "groceries"
        #expect(store.related(to: other).isEmpty)
    }
}
}

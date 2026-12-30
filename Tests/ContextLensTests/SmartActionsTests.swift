import Foundation
import Testing
@testable import ContextLens

/// The one-shortcut menu's guesses: cues, the model's reply, typed words, and history.
@MainActor @Suite struct SmartActionsTests {
    @Test func pageKinds() {
        #expect(PageKind.guess(bundle: "com.google.Chrome", url: "https://docs.google.com/document/d/1/edit", title: nil) == .document)
        #expect(PageKind.guess(bundle: "com.apple.Safari", url: "https://arxiv.org/abs/1706.03762", title: nil) == .paper)
        #expect(PageKind.guess(bundle: "com.tinyspeck.slackmacgap", url: nil, title: nil) == .chat)
        #expect(PageKind.guess(bundle: "com.apple.Safari", url: "https://example.com/a", title: nil) == .web)
    }

    @Test func editableSelectionLeadsWithEdits() {
        var c = SmartCues()
        c.selection = "we was planning to launch in september"; c.editable = true; c.kind = .document
        let top = SmartGuess.candidates(c).max { $0.score < $1.score }!.action
        #expect(top.isEdit)
    }

    @Test func readOnlyWordLeadsWithExplain() {
        var c = SmartCues()
        c.selection = "transformer"; c.kind = .paper
        #expect(SmartGuess.candidates(c).max { $0.score < $1.score }!.action == .explain)
    }

    @Test func linkLeadsWhenNothingSelected() throws {
        var c = SmartCues()
        c.link = URL(string: "https://example.com"); c.word = "example"
        let top = SmartGuess.candidates(c).max { $0.score < $1.score }!.action
        #expect(top == .openLink(try #require(c.link)))
    }

    @Test func parsesTheModelsReply() {
        let keys = ["explain", "sum_view", "edit:tighten", "edit:spelling"]
        let v = SmartRanker.parse("1. tighten\n- `edit:spelling`\nexplain\nQ: Why does Rubin matter?\nQ: not a question\nWHY: polishing a draft.", keys: keys)
        #expect(v.order == ["edit:tighten", "edit:spelling", "explain"])
        #expect(v.questions == ["Why does Rubin matter?"])
        #expect(v.why == "Polishing a draft")
    }

    @Test func typedWordsRoute() {
        var c = SmartCues()
        c.selection = "hello"; c.editable = true
        #expect(SmartMenuModel.route("make it friendlier", cues: c) == .editOwn)
        #expect(SmartMenuModel.route("what does this mean", cues: c) == .ask)
        c.editable = false
        #expect(SmartMenuModel.route("make it friendlier", cues: c) == .ask)
    }

    @Test func historyFavorsTheSameDocument() {
        var c = SmartCues()
        c.bundle = "com.google.Chrome"; c.title = "Plan - Google Docs"; c.selection = "launch plan review"; c.editable = true
        let same = SmartEvent(at: Date(), bundle: c.bundle, host: nil, title: c.title, words: ["launch", "plan"], action: "edit:tighten", editable: true)
        let old = SmartEvent(at: Date().addingTimeInterval(-7 * 86400), bundle: c.bundle, host: nil, title: c.title, words: ["launch"], action: "explain", editable: true)
        let other = SmartEvent(at: Date(), bundle: "com.apple.Safari", host: "x.com", title: "Other", words: ["cats"], action: "explain", editable: false)
        #expect(SmartHistory.relevance(same, to: c) > 0.7)
        #expect(SmartHistory.relevance(old, to: c) < 0.1)
        #expect(SmartHistory.relevance(other, to: c) < 0.1)
    }
}

@MainActor @Suite struct SmartMenuPickTests {
    /// The first row is highlighted when the menu opens (Return runs it), and stays the first row while the model
    /// reorders an untouched menu. Nothing runs until Return or a pick.
    @Test func opensOnTheFirstRowAndReturnRunsIt() {
        let vm = SmartMenuModel(cues: SmartCues(), actions: [.explain, .summarizeView], earlier: nil)
        var ran: SmartAction?
        vm.run = { a, _ in ran = a }
        #expect(vm.highlighted == 0)
        vm.apply(SmartVerdict(order: ["sum_view", "explain"]), by: "test")
        #expect(ran == nil)
        #expect(vm.highlighted == 0)
        vm.submit()
        #expect(ran == .summarizeView)
    }

    @Test func upFromTheFirstGoesToTheLast() {
        let vm = SmartMenuModel(cues: SmartCues(), actions: [.explain, .summarizeView, .ask], earlier: nil)
        vm.move(-1)
        #expect(vm.highlighted == 2)
        vm.move(1)
        #expect(vm.highlighted == 0)
    }
}

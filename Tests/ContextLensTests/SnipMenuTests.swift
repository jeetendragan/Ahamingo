import Testing
import Foundation
@testable import ContextLens

/// The snip card's choices: what the snip is, and which choices are offered when.
@MainActor @Suite struct SnipMenuTests {
    private func ctx(selection: String? = nil, word: String? = nil, sentence: String? = nil, element: String? = nil) -> CapturedContext {
        var c = CapturedContext(appName: "Google Chrome")
        c.windowTitle = "Nvidia unveils Rubin at GTC"
        c.selection = selection
        c.hoveredWord = word
        c.hoveredSentence = sentence
        c.elementText = element
        return c
    }

    @Test func selectionWins() {
        let s = Snip.from(ctx(selection: "  NVLink 6  ", word: "Rubin", sentence: "Rubin ships next year."))
        #expect(s == Snip(kind: .selection, text: "NVLink 6", word: nil))
    }

    @Test func pointerShowsTheSentenceAroundTheWord() {
        let s = Snip.from(ctx(word: "Rubin", sentence: "Huang said Rubin ships next year."))
        #expect(s?.kind == .pointer)
        #expect(s?.text == "Huang said Rubin ships next year.")
        #expect(s?.word == "Rubin")
    }

    @Test func longElementTextIsCutToTheWord() {
        let long = String(repeating: "filler words here ", count: 30) + "the Rubin platform ships" + String(repeating: " more", count: 20)
        let s = Snip.from(ctx(word: "Rubin", element: long))!
        #expect(s.text.hasPrefix("…"))
        #expect(s.text.dropFirst().first?.isLetter == true && s.text.split(separator: " ").dropFirst().allSatisfy { ["filler", "words", "here", "the", "Rubin", "platform", "ships", "more"].contains(String($0)) })
        #expect(s.text.contains("Rubin"))
        #expect(s.text.count <= 240)
    }

    @Test func nothingSelectedOrUnderThePointer() {
        #expect(Snip.from(ctx()) == nil)
        #expect(Snip.from(ctx(selection: "   ")) == nil)
    }

    @Test func menuOrder() {
        #expect(SnipChoice.menu(for: ctx(word: "Rubin", sentence: "Rubin ships.")).map(\.key) == ["snip", "summarize", "type"])
        // Nothing to explain: summarizing comes first, and is what counts down.
        #expect(SnipChoice.menu(for: ctx()).map(\.key) == ["summarize", "type"])
    }

    @Test func typingIsNeverStartedForYou() {
        #expect(!SnipChoice.type.counts)
        #expect(SnipChoice.summarize.counts)
    }

    @Test func nothingRunsByItself() {
        #expect(SnipCountdown.seconds == 0)   // the countdown is gone
    }

    @Test func card() async throws {
        let vm = LensViewModel()
        vm.showReading(askFirst: true, ask: true)
        vm.start(context: ctx(word: "Rubin", sentence: "Huang said Rubin ships next year."), client: OllamaClient(model: "none", webSearch: false))
        #expect(vm.menu.map(\.key) == ["snip", "summarize", "type"])
        #expect(vm.highlighted == 0 && !vm.counting)   // nothing counts down any more
        vm.moveHighlight(-1)                       // wraps to the last choice
        #expect(vm.highlighted == 2 && !vm.counting)
        vm.addQuestions(["When does Rubin ship to clouds?"])
        #expect(vm.menu.map(\.key) == ["snip", "summarize", "question", "type"])
        #expect(vm.highlighted == 3)               // still on "start typing"
        vm.draft = "who"                           // typing closes the menu
        #expect(vm.menu.isEmpty && vm.mode == .ask)
        vm.draft = ""                              // deleting it all brings it back
        #expect(vm.menu.count == 4 && vm.highlighted == 3)
        vm.moveHighlight(1)                        // wraps to Explain this
        #expect(vm.highlighted == 0 && !vm.counting)
    }

    @Test func askCardWaitsForAPick() async throws {
        let vm = LensViewModel()
        vm.showReading(askFirst: true, ask: true)
        vm.start(context: ctx(word: "Rubin", sentence: "Huang said Rubin ships next year."), client: OllamaClient(model: "none", webSearch: false))
        try await Task.sleep(for: .milliseconds(300))
        #expect(!vm.menu.isEmpty && !vm.isWorking)  // still waiting
        vm.choose(0)
        for _ in 0..<40 where !vm.menu.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(vm.mode == .explain)               // "Explain this" ran when picked
        vm.cancel()
    }

    @Test func lookupExplainsAtOnce() {
        let vm = LensViewModel()
        vm.showReading(askFirst: true)
        vm.start(context: ctx(word: "Rubin", sentence: "Huang said Rubin ships next year."), client: OllamaClient(model: "none", webSearch: false))
        #expect(vm.menu.isEmpty && vm.mode == .explain && vm.isWorking)
        vm.cancel()
    }
}

import Testing
@testable import ContextLens

/// A question in a card is answered with the screen when it's about the screen, and like a web search when it isn't.
@Suite struct AskScopeTests {
    /// A made-up researcher's publications page.
    var papers: CapturedContext {
        var c = CapturedContext()
        c.appName = "Google Chrome"
        c.windowTitle = "Robin Vale"
        c.hoveredSentence = "Stepper: Action Diffusion for Steerable Humanoid Control"
        c.pageText = """
            Robin Vale. About Publications Software Contact. BlockWorld: Learning and Planning via Mixed Action Blocks \
            Across Multiple Time Scales. A world model combines variable-length action chunks and goal-conditioned action \
            generation for planning. Stepper: Action Diffusion for Steerable Humanoid Control. \
            State-action diffusion predicts future motion. LATCH: Image Editing as a 3D Prior for Open-world Manipulation.
            """
        return c
    }

    @Test(arguments: [
        "who wrote this?",
        "what does it mean?",
        "Summarize what's on my screen.",
        "Explain it simply",
        "Why does it matter?",
        "what is a world model",
        "how does diffusion work",
        "what is humanoid control",
        "is LATCH open source?",
        "what are the authors' other papers",
        "eli5",
    ])
    func aboutTheScreen(_ q: String) {
        #expect(AskScope.quick(q, context: papers) == .screen, "\(q)")
    }

    /// Nothing on the screen settles these, so the model is asked.
    @Test(arguments: [
        "what is pasadena?",
        "weather in Tokyo tomorrow",
        "who won the 2026 world cup",
        "best ramen in san francisco",
    ])
    func forTheModel(_ q: String) {
        #expect(AskScope.quick(q, context: papers) == nil, "\(q)")
    }

    @Test func modelReplies() {
        #expect(AskScope.parse("GENERAL") == .general)
        #expect(AskScope.parse(" general.\n") == .general)
        #expect(AskScope.parse("SCREEN") == .screen)
        #expect(AskScope.parse("") == .screen)                 // no answer keeps the screen
        #expect(AskScope.parse("SCREEN, not GENERAL") == .screen)
    }
}

/// "Summarize my view": the button, ⌘1, or "1" typed by hand all mean the same request about the screen.
@Suite struct SummarizeTests {
    @Test(arguments: ["1", " 1 ", "⌘1", "cmd+1"])
    func shortcutDigitMeansSummarize(_ typed: String) {
        #expect(AskStarters.expand(typed) == AskStarters.summarize)
    }

    @Test func otherQuestionsStayAsTyped() {
        #expect(AskStarters.expand("1 or 2?") == "1 or 2?")
        #expect(AskStarters.expand("what is pasadena?") == "what is pasadena?")
    }

    @Test func summarizeUsesTheScreen() {
        #expect(AskScope.quick(AskStarters.summarize, context: CapturedContext()) == .screen)
    }

    @Test func summarizeAsksForTheWholePage() {
        var c = CapturedContext()
        c.hoveredWord = "in"
        c.pageText = "Anthropic shares rose on their first day of trading."
        let text = (Prompt.userContent(for: c, question: AskStarters.summarize).last?["text"] as? String) ?? ""
        #expect(text.contains("Summarize the whole page"))
        #expect(!text.contains("Answer that question about the thing I'm pointing at"))
    }

    @Test @MainActor func typingOneInAWaitingCardSummarizes() {
        let vm = LensViewModel()
        vm.showReading(askFirst: true, ask: true)
        vm.ask("1")
        #expect(vm.queued == AskStarters.summarize)
        vm.cancel()
    }

    /// An answer about the screen that also cites web pages says so.
    @Test func theLineSaysWhereTheAnswerCameFrom() {
        #expect(ScopeLine.status(.screen, working: false, alsoWeb: false) == "From this page")
        #expect(ScopeLine.status(.screen, working: false, alsoWeb: true) == "From this page and the web")
        #expect(ScopeLine.status(.screen, working: true, alsoWeb: true) == "Reading this page…")
        #expect(ScopeLine.status(.general, working: false, alsoWeb: true) == "From the web")
    }
}

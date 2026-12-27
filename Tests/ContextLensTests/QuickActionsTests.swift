import Foundation
import Testing
@testable import ContextLens

@MainActor @Suite struct QuickActionsTests {
    @Test func math() {
        #expect(QuickMath.evaluate("10/4") == 2.5)
        #expect(QuickMath.evaluate("10/4 = ?") == 2.5)
        #expect(QuickMath.evaluate("what's 15% of 80") == 12)
        #expect(QuickMath.evaluate("(3+4)*2") == 14)
        #expect(QuickMath.evaluate("2^10") == 1024)
        #expect(QuickMath.evaluate("2**3") == 8)
        #expect(QuickMath.evaluate("1,250 x 12") == 15000)
        #expect(QuickMath.evaluate("$40 * 3") == 120)
        #expect(QuickMath.evaluate("12k / 4") == 3000)
        #expect(QuickMath.evaluate("-3 + 5") == 2)
        #expect(QuickMath.evaluate("7 ÷ 2") == 3.5)
        #expect(QuickMath.evaluate("sqrt 16 + 1") == 5)
        #expect(QuickMath.evaluate("100 - 20%") == 99.8)
    }

    @Test func notMath() {
        for t in ["2026", "10", "1/0", "hello", "10 people", "what is a mortgage", "1,2", "(3+4", "x", "fix 2 bugs", "10-12 people"] {
            #expect(QuickMath.evaluate(t) == nil, "\(t)")
        }
    }

    @Test func formats() {
        #expect(QuickMath.format(2.5) == "2.5")
        #expect(QuickMath.format(15000) == "15,000")
        #expect(QuickMath.format(15000, grouping: false) == "15000")
        #expect(QuickMath.format(1.0 / 3) == "0.3333333333")
        #expect(QuickMath.format(0.1 + 0.2) == "0.3")
    }

    @Test func notesIntent() {
        #expect(TypedIntent.note("save this to notes") == .some(nil))
        #expect(TypedIntent.note("Save this text to my notes with an appropriate title") == .some(nil))
        #expect(TypedIntent.note("add it to apple notes") == .some(nil))
        #expect(TypedIntent.note("make a note") == .some(nil))
        #expect(TypedIntent.note("note this down") == .some(nil))
        #expect(TypedIntent.note("save to notes titled Q3 plan") == .some("Q3 plan"))
        #expect(TypedIntent.note("save this to notes called “Trip ideas”") == .some("Trip ideas"))
        #expect(TypedIntent.note("add notes to the code") == nil)
        #expect(TypedIntent.note("what are notes in music") == nil)
        #expect(TypedIntent.note("make it friendlier") == nil)
    }

    @Test func boxRoutes() {
        var c = SmartCues()
        c.selection = "We should ship the new onboarding next week."
        c.editable = true
        #expect(SmartMenuModel.route("10/4 =", cues: c) == .calc("10/4 ="))
        #expect(SmartMenuModel.route("save this to notes", cues: c) == .saveNote(nil))
        #expect(SmartMenuModel.route("make it friendlier", cues: c) == .editOwn)
        c.editable = false
        #expect(SmartMenuModel.route("why next week?", cues: c) == .ask)
    }

    @Test func selectedMathComesFirst() {
        var c = SmartCues()
        c.selection = "1,250 x 12"
        let top = SmartGuess.candidates(c).max { $0.score < $1.score }
        #expect(top?.action == .calc("1,250 x 12"))
        #expect(SmartAction.calc("1,250 x 12").title(c) == "= 15,000")
    }

    @Test func noteBody() {
        let html = NotesSaver.html(title: "A <b> title", text: "line one\n\nline \"two\"", from: "Docs", url: "https://example.com/x")
        #expect(html.hasPrefix("<div><h1>A &lt;b&gt; title</h1></div><div>line one</div><div><br></div><div>line &quot;two&quot;</div>"))
        #expect(html.contains("<a href=\"https://example.com/x\">Docs</a>"))
        #expect(!NotesSaver.html(title: "t", text: "x", from: nil, url: "javascript:alert(1)").contains("href"))
        #expect(NotesSaver.literal("a\"b\\c") == "\"a\\\"b\\\\c\"")
        #expect(NotesSaver.cleanTitle("Title: \"Onboarding launch plan.\"\nmore") == "Onboarding launch plan")
        #expect(NotesSaver.fallbackTitle("We should ship the new onboarding flow next week after review") == "We should ship the new onboarding flow next")
    }
}

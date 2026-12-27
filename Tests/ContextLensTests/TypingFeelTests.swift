import Testing
import Foundation
@testable import ContextLens

@Suite(.serialized) struct TypingFeelTests {
    @Test func ghostFinishesAKnownQuestion() {
        let c = ["When does Rubin ship to clouds?", "What is NVLink 6?"]
        #expect(TypingFeel.ghost(for: "when does r", in: c) == "ubin ship to clouds?")
        #expect(TypingFeel.ghost(for: "WHAT IS nv", in: c) == "Link 6?")
    }

    @Test func ghostWaitsForAFewLettersAndNeedsAMatch() {
        let c = ["When does Rubin ship to clouds?"]
        #expect(TypingFeel.ghost(for: "wh", in: c) == nil)
        #expect(TypingFeel.ghost(for: "who makes it", in: c) == nil)
        #expect(TypingFeel.ghost(for: "When does Rubin ship to clouds?", in: c) == nil)   // already whole
    }

    @Test func presetsAreTellable() {
        #expect(TypingFeel.standard.presetName == "Calm + Smart")
        var f = TypingFeel.calm
        #expect(f.presetName == "Calm")
        f.size = 17.5
        #expect(f.presetName == "Calm")              // text size is yours
        f.glow = 0.1
        #expect(f.presetName == "Custom")
    }

    @Test func settingRoundTrips() {
        let keys = ["typeSize", "typeGlow", "typeBounce", "typeKeySounds", "typeSendSound", "typeHint", "typeGhost"]
        let d = UserDefaults.standard
        let old = keys.map { d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, old) { d.set(v, forKey: k) } }
        keys.forEach { d.removeObject(forKey: $0) }
        #expect(TypingFeel.current == .standard)
        TypingFeel.current = .playful
        #expect(TypingFeel.current == .playful)
    }

    @Test func pastQuestionsNeedTwoWholeWords() {
        let past = ["what is the capital of peru?"]
        #expect(TypingFeel.ghost(for: "what", in: [], past: past) == nil)
        #expect(TypingFeel.ghost(for: "what is", in: [], past: past) == nil)
        #expect(TypingFeel.ghost(for: "what is t", in: [], past: past) == "he capital of peru?")
    }

    @Test func chipWaitsForWholeWords() {
        #expect(TypingFeel.settled("who won the wor") == "who won the")
        #expect(TypingFeel.settled("who won ") == "who won ")
        #expect(TypingFeel.settled("pasadena?") == "pasadena?")
    }

    @Test func historyKeepsNewestFirstWithoutRepeats() {
        let d = UserDefaults.standard
        let old = (d.object(forKey: "askHistory"), d.object(forKey: "typeGhost"))
        defer { d.set(old.0, forKey: "askHistory"); d.set(old.1, forKey: "typeGhost") }
        d.set(true, forKey: "typeGhost")
        d.removeObject(forKey: "askHistory")
        TypingFeel.remember("what is nvlink 6?")
        TypingFeel.remember("who makes rubin?")
        TypingFeel.remember("What is NVLink 6?")
        TypingFeel.remember("hi")                      // too short to be worth finishing
        TypingFeel.remember(AskStarters.summarize)     // a button, not a question
        #expect(TypingFeel.history == ["What is NVLink 6?", "who makes rubin?"])
    }
}

import Foundation
import Testing
@testable import ContextLens

struct PersonaTests {
    @Test func assistantLeavesPromptAlone() {
        #expect(Persona.assistant.promptLine.isEmpty)
    }

    @Test func toneAndHonestyGoIntoPrompt() {
        let line = Persona.bubbly.promptLine
        #expect(line.contains("Upbeat"))
        #expect(line.contains("Emoji"))
        #expect(line.contains("never invent"))
        #expect(Persona.professional.promptLine.contains("extra brief"))
    }

    @Test func importedFileIsClamped() throws {
        let json = #"{"name":"  ","tone":"nope","tint":[3,-1],"instructions":"\#(String(repeating: "x", count: 2000))","symbol":"not.a.symbol","experience":"zzz","voice":{"rate":9,"pitch":9,"speak":"whole"}}"#
        let p = try JSONDecoder().decode(Persona.self, from: Data(json.utf8)).sanitized()
        #expect(p.name == "Imported")
        #expect(p.tone == .assistant)
        #expect(p.tint == [1, 0, 0.5])
        #expect(p.instructions.count == Persona.instructionLimit)
        #expect(p.experience == "standard")
        #expect(p.voice.pitch == 2 && p.voice.rate == 1)
    }

    @Test func roundTrips() throws {
        let data = try JSONEncoder().encode(Persona.mentor)
        #expect(try JSONDecoder().decode(Persona.self, from: data) == Persona.mentor)
    }

    @MainActor @Test func spokenTextHasNoMarkdown() {
        let s = PersonaVoice.spoken("# Latency\n_Term · Delay_\nThe [wait](https://x.com) is **short**.")
        #expect(!s.contains("#") && !s.contains("**") && !s.contains("http") && !s.contains("_"))
        #expect(PersonaVoice.firstLines("# Latency\n_Term · Delay_\nThe wait.\n- **A:** b") == "Latency. The wait.")
    }

    @Test func calmerMotionStillAppears() {
        let still = Motion.appear(level: 0)
        #expect(still.scale == 1)
        #expect(Motion.appear(level: 1.6).scale < Motion.appear(level: 1).scale)
    }
}

struct PersonaVoiceLookupTests {
    @MainActor @Test func voiceUnderAnOldIdentifierStillResolves() {
        guard let v = PersonaVoice.voices.first(where: { $0.identifier.contains(".compact.") }) else { return }
        let old = v.identifier.replacingOccurrences(of: ".compact.", with: ".super-compact.")
        #expect(PersonaVoice.voice(for: old)?.name == v.name)
    }
}

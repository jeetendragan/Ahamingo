import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Who Ahamingo is: how it talks (tone, length, emoji, what it calls you), how it looks and moves (its colour and an
/// experience preset), and how it sounds (a spoken voice). Settings › Personality.
///
/// A persona changes the wording only. The prompt line it adds says so: never the facts, never how sure an answer
/// sounds. The default, Assistant, adds nothing to the prompt, so answers are exactly what they were before.
struct Persona: Codable, Equatable, Identifiable {
    enum Tone: String, Codable, CaseIterable, Identifiable {
        case assistant, friendly, bubbly, professional, mentor, witty
        var id: String { rawValue }
        var label: String {
            switch self {
            case .assistant: "Assistant"
            case .friendly: "Friendly"
            case .bubbly: "Bubbly"
            case .professional: "Professional"
            case .mentor: "Mentor"
            case .witty: "Witty"
            }
        }
        /// What the model is told. Empty for the assistant: that's the prompt as it always was.
        var instruction: String {
            switch self {
            case .assistant: ""
            case .friendly: "Warm and conversational, like a knowledgeable friend: plain everyday words, a relaxed rhythm."
            case .bubbly: "Upbeat and excited, genuinely delighted by interesting facts: lively words and the odd exclamation mark."
            case .professional: "Crisp, neutral and precise, like a briefing for a busy executive: no filler, no exclamation marks."
            case .mentor: "Patient and encouraging, like a good teacher: say why it matters, and use one simple comparison when it helps."
            case .witty: "Dry and lightly witty: at most one short playful aside, never at the expense of clarity."
            }
        }
    }

    enum Speak: String, Codable, CaseIterable, Identifiable {
        case off, summary, whole
        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: "Only when I click the speaker"
            case .summary: "Read the first lines aloud"
            case .whole: "Read the whole answer aloud"
            }
        }
    }

    struct Voice: Codable, Equatable {
        /// An AVSpeechSynthesisVoice identifier; nil is the system's voice for your language.
        var id: String?
        /// 0…1, where 0.5 is normal speed.
        var rate: Double = 0.5
        /// 0.5…2, where 1 is the voice's own pitch.
        var pitch: Double = 1
        var speak: Speak = .off
    }

    var id: String
    var name: String
    var symbol: String
    var blurb: String
    var tone: Tone
    /// 0 = as brief as possible, 0.5 = as now, 1 = a little chattier (always inside the card's word limit).
    var chattiness: Double = 0.5
    var emoji = false
    /// What it calls you in conversation ("" = nothing). Kept on this Mac; only sent inside the prompt.
    var nickname = ""
    /// Anything else, in your words ("use British spelling", "explain like I'm a designer").
    var instructions = ""
    /// The colour of its glyph, question box and highlights, as RGB 0…1.
    var tint: [Double]
    /// The experience preset it brings with it (Experience.swift).
    var experience: String
    var voice = Voice()
    /// The little word in the card while it works.
    var working: String = "Thinking…"

    init(id: String, name: String, symbol: String, blurb: String, tone: Tone, chattiness: Double = 0.5, emoji: Bool = false,
         nickname: String = "", instructions: String = "", tint: [Double], experience: String, voice: Voice = Voice(),
         working: String = "Thinking…") {
        (self.id, self.name, self.symbol, self.blurb, self.tone, self.chattiness, self.emoji) = (id, name, symbol, blurb, tone, chattiness, emoji)
        (self.nickname, self.instructions, self.tint, self.experience, self.voice, self.working) = (nickname, instructions, tint, experience, voice, working)
    }

    /// Files from other versions may lack newer fields: those get their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = Persona.assistant
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "mine-" + UUID().uuidString.prefix(8).lowercased()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Imported"
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "person.crop.circle"
        blurb = try c.decodeIfPresent(String.self, forKey: .blurb) ?? ""
        tone = (try? c.decodeIfPresent(Tone.self, forKey: .tone)) ?? .assistant
        chattiness = try c.decodeIfPresent(Double.self, forKey: .chattiness) ?? 0.5
        emoji = try c.decodeIfPresent(Bool.self, forKey: .emoji) ?? false
        nickname = try c.decodeIfPresent(String.self, forKey: .nickname) ?? ""
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        tint = try c.decodeIfPresent([Double].self, forKey: .tint) ?? base.tint
        experience = try c.decodeIfPresent(String.self, forKey: .experience) ?? "standard"
        voice = (try? c.decodeIfPresent(Voice.self, forKey: .voice)) ?? Voice()
        working = try c.decodeIfPresent(String.self, forKey: .working) ?? "Thinking…"
    }

    var builtIn: Bool { Persona.builtIns.contains { $0.id == id } }
    /// Ahamingo's own colour. It has a light and a dark version, unlike a colour you pick yourself.
    static let flamingo = [0.812, 0.165, 0.314]
    var color: Color { tint == Self.flamingo ? Brand.accent : Color(red: tint[safe: 0] ?? 0.42, green: tint[safe: 1] ?? 0.4, blue: tint[safe: 2] ?? 0.95) }

    // MARK: Built in

    static let assistant = Persona(id: "assistant", name: "Assistant", symbol: "sparkle",
                                   blurb: "Calm and to the point. Answers first, nothing extra. This is how Ahamingo has always talked.",
                                   tone: .assistant, tint: flamingo, experience: "standard")
    static let friendly = Persona(id: "friendly", name: "Friendly", symbol: "face.smiling",
                                  blurb: "Warm and easygoing, like a friend who happens to know.",
                                  tone: .friendly, chattiness: 0.6, tint: [0.96, 0.52, 0.24], experience: "calm",
                                  voice: Voice(rate: 0.5, pitch: 1.05), working: "Having a look…")
    static let bubbly = Persona(id: "bubbly", name: "Bubbly", symbol: "party.popper",
                                blurb: "Excited about everything, with emoji, bounce and bright sounds.",
                                tone: .bubbly, chattiness: 0.7, emoji: true, tint: [0.93, 0.30, 0.62], experience: "playful",
                                voice: Voice(rate: 0.56, pitch: 1.25), working: "Ooh, digging in…")
    static let professional = Persona(id: "professional", name: "Professional", symbol: "briefcase",
                                      blurb: "Crisp briefings, no fluff, no sounds. Solid cards that stay out of the way.",
                                      tone: .professional, chattiness: 0.2, tint: [0.25, 0.45, 0.68], experience: "minimal",
                                      voice: Voice(rate: 0.52, pitch: 0.92), working: "Researching…")
    static let mentor = Persona(id: "mentor", name: "Mentor", symbol: "graduationcap",
                                blurb: "Explains why things matter, with a simple comparison when it helps.",
                                tone: .mentor, chattiness: 0.65, tint: [0.10, 0.60, 0.50], experience: "calm",
                                voice: Voice(rate: 0.46, pitch: 1.0), working: "Working it out…")
    static let builtIns = [assistant, friendly, bubbly, professional, mentor]

    // MARK: Prompt

    /// Added to the end of the system prompt of cards and answers (never edits: those are in your own voice).
    var promptLine: String {
        var parts: [String] = []
        if !tone.instruction.isEmpty { parts.append("Tone: \(tone.instruction)") }
        if chattiness < 0.35 { parts.append("Length: be extra brief, the fewest words that answer it.") }
        if chattiness > 0.65 { parts.append("Length: a short natural lead-in is fine, but stay inside the word limit.") }
        if emoji { parts.append("Emoji: at most one fitting emoji, in the summary sentence only, never in the heading or type line.") }
        let nick = nickname.trimmed.prefix(40)
        if !nick.isEmpty { parts.append("The user likes to be called \(nick); use it at most once, and only in answers to their questions.") }
        let extra = instructions.trimmed.prefix(Persona.instructionLimit)
        if !extra.isEmpty { parts.append("The user's own style wishes: \(extra)") }
        guard !parts.isEmpty else { return "" }
        return """


            Personality (\(name.trimmed.prefix(40))): \(parts.joined(separator: " "))
            The personality changes only the wording. Keep the requested format, the facts, the links and the length limit exactly; \
            never invent, round up or overstate anything to fit the tone, and say plainly when something is uncertain.
            """
    }

    static let instructionLimit = 600

    /// A file someone else made: clamp everything to what Settings could have produced.
    func sanitized() -> Persona {
        var p = self
        p.name = String(p.name.trimmed.prefix(40)).isEmpty ? "Imported" : String(p.name.trimmed.prefix(40))
        p.blurb = String(p.blurb.prefix(200))
        p.instructions = String(p.instructions.prefix(Self.instructionLimit))
        p.nickname = String(p.nickname.prefix(40))
        p.working = String(p.working.prefix(30)).isEmpty ? "Thinking…" : String(p.working.prefix(30))
        p.chattiness = min(1, max(0, p.chattiness))
        p.tint = (0..<3).map { min(1, max(0, p.tint[safe: $0] ?? 0.5)) }
        p.voice.rate = min(1, max(0, p.voice.rate))
        p.voice.pitch = min(2, max(0.5, p.voice.pitch))
        if NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil) == nil { p.symbol = "person.crop.circle" }
        if Experience.preset(p.experience) == nil { p.experience = "standard" }
        return p
    }

    /// A sample answer in this persona's voice, for the Settings preview (no model call).
    var sample: (title: String, type: String, summary: String, bullets: [(String, String)]) {
        let e = emoji ? "⚡ " : ""
        let summary: String
        switch tone {
        case .assistant: summary = "The delay between asking for something and the first of it coming back, usually in milliseconds."
        case .friendly: summary = "It's the little wait between asking for something and getting it back, like the pause on a bad phone line."
        case .bubbly: summary = "\(e)It's the tiny wait between asking and getting an answer back, and shaving it down is what makes apps feel snappy!"
        case .professional: summary = "Delay between a request and the first byte of the response, in milliseconds. It drives perceived responsiveness."
        case .mentor: summary = "The time before a reply starts arriving. Think of a letter's time in the post, not the time to read it. People feel it more than raw speed."
        case .witty: summary = "The awkward pause between asking a computer something and it answering. Shorter is better, as with most pauses."
        }
        let lead = tone == .bubbly ? summary : e + summary
        let nick = nickname.trimmed.isEmpty ? "" : ", \(nickname.trimmed)"
        return ("Latency", "Term · Delay before data arrives", lead,
                chattiness < 0.35
                    ? [("Example", "a 40 ms ping")]
                    : [("Example", "a 40 ms ping to a game server"), ("Here", "why the call felt laggy\(tone == .friendly || tone == .bubbly ? nick : "")")])
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Store

/// The persona in use and the ones you made. Defaults `persona` (JSON of the one in use) and `personas` (yours).
@MainActor final class PersonaStore: ObservableObject {
    static let shared = PersonaStore()
    private let d = UserDefaults.standard

    @Published private(set) var current: Persona
    @Published private(set) var mine: [Persona]

    /// Read from any thread (prompts are built off the main actor too).
    nonisolated(unsafe) static var active: Persona = PersonaStore.load()

    private init() {
        current = Self.load()
        mine = (UserDefaults.standard.data(forKey: "personas")).flatMap { try? JSONDecoder().decode([Persona].self, from: $0) } ?? []
    }

    nonisolated static func load() -> Persona {
        guard let data = UserDefaults.standard.data(forKey: "persona"),
              let p = try? JSONDecoder().decode(Persona.self, from: data) else { return .assistant }
        // Built-in ones are never edited (a change makes a copy), so take today's version, not the one saved back then.
        return Persona.builtIns.first { $0.id == p.id } ?? p
    }

    var all: [Persona] { Persona.builtIns + mine }

    /// Switch to a persona. With `look`, its experience preset comes along (colour always does).
    func select(_ p: Persona, look: Bool = UserDefaults.standard.object(forKey: "personaDrivesLook") as? Bool ?? true) {
        save(p)
        if look, let e = Experience.preset(p.experience) { e.apply() }
    }

    /// A change to the one in use. A built-in one is copied first, so the originals stay as they were.
    func edit(_ change: (inout Persona) -> Void) {
        var p = current
        change(&p)
        guard p != current else { return }
        if p.builtIn {
            p.id = "mine-" + UUID().uuidString.prefix(8).lowercased()
            p.name = "My " + current.name
        }
        if let i = mine.firstIndex(where: { $0.id == p.id }) { mine[i] = p } else { mine.append(p) }
        saveMine()
        save(p)
    }

    func delete(_ p: Persona) {
        mine.removeAll { $0.id == p.id }
        saveMine()
        if current.id == p.id { select(.assistant) }
    }

    func add(_ p: Persona) {
        var p = p.sanitized()
        if all.contains(where: { $0.id == p.id }) { p.id = "mine-" + UUID().uuidString.prefix(8).lowercased() }
        mine.append(p)
        saveMine()
        select(p)
    }

    private func save(_ p: Persona) {
        current = p
        Self.active = p
        d.set(try? JSONEncoder().encode(p), forKey: "persona")
        NotificationCenter.default.post(name: .personaChanged, object: nil)
    }

    private func saveMine() { d.set(try? JSONEncoder().encode(mine), forKey: "personas") }

    // MARK: Files

    /// Saves the persona in use as a small JSON file to share.
    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(current.name).ahamingo-persona.json"
        panel.message = "A persona file holds its name, tone, look and voice settings. What it calls you is left out."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var p = current
        p.nickname = ""   // personal: stays on this Mac
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(p).write(to: url)
    }

    /// Adds a persona from a file and switches to it. Returns an error to show, or nil.
    func importFile() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Pick a persona file (.ahamingo-persona.json)."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let data = try? Data(contentsOf: url), data.count < 64_000,
              let p = try? JSONDecoder().decode(Persona.self, from: data) else {
            return "That file isn't a persona Ahamingo can read."
        }
        add(p)
        return nil
    }
}

extension Notification.Name {
    static let personaChanged = Notification.Name("personaChanged")
}

// MARK: - Spoken voice

/// Reads answers aloud in the persona's voice, with the Mac's own voices (on this Mac, free).
@MainActor final class PersonaVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = PersonaVoice()
    private let synth = AVSpeechSynthesizer()
    /// What's being read (an answer's text), so its card can show a stop button.
    @Published private(set) var speaking: String?

    override private init() {
        super.init()
        synth.delegate = self
    }

    /// Voices for the language you use, the better ones first.
    static var voices: [AVSpeechSynthesisVoice] {
        let lang = (Locale.current.language.languageCode?.identifier ?? "en")
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(lang) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }

    /// The voice picked in Settings. Looking it up by identifier alone fails for some voices the list offers
    /// (the "super-compact" ones answer nil), which played the system voice instead: take the listed voice itself,
    /// then any installed voice with the same name and language.
    static func voice(for id: String) -> AVSpeechSynthesisVoice? {
        let all = AVSpeechSynthesisVoice.speechVoices()
        if let v = all.first(where: { $0.identifier == id }) { return v }
        if let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        // com.apple.voice.<size>.<lang>.<Name>: same name and language in another size.
        let parts = id.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        let name = String(parts[parts.count - 1]), lang = String(parts[parts.count - 2])
        return all.first { $0.name == name && $0.language == lang } ?? all.first { $0.name == name }
    }

    func speak(_ text: String, as persona: Persona = PersonaStore.active, key: String? = nil) {
        stop()
        let t = Self.spoken(text)
        guard !t.isEmpty else { return }
        let u = AVSpeechUtterance(string: t)
        u.voice = persona.voice.id.flatMap(Self.voice(for:))
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        // AVSpeechUtterance's rate runs 0…1 with 0.5 as normal; keep it in the range people can follow.
        u.rate = Float(0.35 + persona.voice.rate * 0.3)
        u.pitchMultiplier = Float(persona.voice.pitch)
        speaking = key ?? text
        synth.speak(u)
    }

    /// After an answer: read it if the persona says to.
    func answered(_ markdown: String) {
        let p = PersonaStore.active
        switch p.voice.speak {
        case .off: return
        case .summary: speak(Self.firstLines(markdown), as: p, key: markdown)
        case .whole: speak(markdown, as: p, key: markdown)
        }
    }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        speaking = nil
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in if !self.synth.isSpeaking { self.speaking = nil } }
    }

    /// The heading and the summary: what a card says first.
    static func firstLines(_ markdown: String) -> String {
        let c = CardContent(markdown)
        let summary = c.body.map(\.trimmed).first { !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasPrefix("**") } ?? ""
        return [c.title, summary].compactMap { $0 }.joined(separator: ". ")
    }

    /// Markdown as something to read: no links, marks or the type line's underscores.
    static func spoken(_ markdown: String) -> String {
        var s = SourceLinks.plain(markdown)
        s = s.replacingOccurrences(of: #"(?m)^\s*#+\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*[-*•]\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[*_`>]+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: " · ", with: ", ")
        return s.trimmed
    }
}

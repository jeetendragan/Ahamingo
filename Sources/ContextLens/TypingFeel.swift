import SwiftUI

/// How typing in a card's question box feels, every part adjustable (Settings › Experience › Typing experience).
/// Three presets mix the parts: Calm (bigger text, a glow that grows as you type, a whoosh on send),
/// Playful (a bounce and a soft musical tick on each key), Smart (where the answer will come from, and a ghost
/// completion Tab accepts). The default is Calm + Smart.
struct TypingFeel: Equatable {
    enum KeySounds: String, CaseIterable { case off, words, keys }

    var size: Double        // typed text, pt
    var glow: Double        // 0…1: how much the rim lights up as the question grows
    var bounce: Double      // 0…1: the box and sparkle hop on each key
    var keySounds: KeySounds
    var sendSound: Bool
    var hint: Bool          // "this page" / "web search" while typing the first question
    var ghost: Bool         // finish a question you've asked before or one suggested, with Tab

    static let calm = TypingFeel(size: 15, glow: 0.8, bounce: 0, keySounds: .off, sendSound: true, hint: false, ghost: false)
    static let playful = TypingFeel(size: 16, glow: 0.5, bounce: 1, keySounds: .keys, sendSound: true, hint: false, ghost: false)
    static let smart = TypingFeel(size: 14, glow: 0.25, bounce: 0, keySounds: .off, sendSound: false, hint: true, ghost: true)
    static let standard = TypingFeel(size: 15, glow: 0.7, bounce: 0, keySounds: .off, sendSound: true, hint: true, ghost: true)
    static let presets: [(String, TypingFeel)] = [("Calm + Smart", standard), ("Calm", calm), ("Playful", playful), ("Smart", smart)]

    /// The preset this matches. Text size is yours and doesn't count.
    var presetName: String { Self.presets.first { $0.1.with(size: size) == self }?.0 ?? "Custom" }
    func with(size: Double) -> TypingFeel { var f = self; f.size = size; return f }
    static let blurbs = ["Calm + Smart": "A soft glow as you type, plus where the answer comes from and questions finished for you.",
                         "Calm": "Bigger text, a glow that grows with your question, a chime when you send.",
                         "Playful": "A hop and a soft musical tick on every key.",
                         "Smart": "Shows where the answer will come from and finishes questions for you. No glow or sounds."]

    private static let d = UserDefaults.standard
    static var current: TypingFeel {
        get {
            let s = standard
            return TypingFeel(size: d.object(forKey: "typeSize") as? Double ?? s.size,
                              glow: d.object(forKey: "typeGlow") as? Double ?? s.glow,
                              bounce: d.object(forKey: "typeBounce") as? Double ?? s.bounce,
                              keySounds: KeySounds(rawValue: d.string(forKey: "typeKeySounds") ?? "") ?? s.keySounds,
                              sendSound: d.object(forKey: "typeSendSound") as? Bool ?? s.sendSound,
                              hint: d.object(forKey: "typeHint") as? Bool ?? s.hint,
                              ghost: d.object(forKey: "typeGhost") as? Bool ?? s.ghost)
        }
        set {
            d.set(newValue.size, forKey: "typeSize"); d.set(newValue.glow, forKey: "typeGlow")
            d.set(newValue.bounce, forKey: "typeBounce"); d.set(newValue.keySounds.rawValue, forKey: "typeKeySounds")
            d.set(newValue.sendSound, forKey: "typeSendSound"); d.set(newValue.hint, forKey: "typeHint")
            d.set(newValue.ghost, forKey: "typeGhost")
            NotificationCenter.default.post(name: .typingFeelChanged, object: nil)
        }
    }

    /// The rest of a question that starts with what's typed: from the candidates (suggested questions first, then
    /// questions asked before), case ignored, only once a few letters are in and only for the last word being typed.
    /// Past questions are only offered once two whole words match, so they don't pop up for anyone looking on.
    static func ghost(for draft: String, in candidates: [String], past: [String] = []) -> String? {
        let typed = draft.trimmingCharacters(in: .newlines)
        guard typed.count >= 3, typed.count <= 40 else { return nil }
        let lower = typed.lowercased()
        for c in candidates where c.count > typed.count && c.lowercased().hasPrefix(lower) {
            return String(c.dropFirst(typed.count))
        }
        guard typed.split(separator: " ").count >= 3 || (typed.hasSuffix(" ") && typed.split(separator: " ").count >= 2) else { return nil }
        for c in past where c.count > typed.count && c.lowercased().hasPrefix(lower) {
            return String(c.dropFirst(typed.count))
        }
        return nil
    }

    /// The draft as far as its last whole word, so the route chip doesn't flip mid-word.
    static func settled(_ draft: String) -> String {
        if draft.hasSuffix(" ") || draft.hasSuffix("?") { return draft }
        guard let space = draft.lastIndex(of: " ") else { return draft.count >= 5 ? draft : "" }
        return String(draft[..<space])
    }

    // Questions asked before, newest first (defaults `askHistory`, on this Mac only).
    static var history: [String] { d.stringArray(forKey: "askHistory") ?? [] }
    /// A deleted chat's questions aren't offered again.
    static func forget(_ questions: [String]) {
        let left = history.filter { !questions.contains($0) }
        if left.count != history.count { d.set(left, forKey: "askHistory") }
    }
    static func remember(_ q: String) {
        let q = q.trimmed
        guard current.ghost, q.count >= 6, q.count <= 120, q != AskStarters.summarize else { return }
        var h = history.filter { $0.caseInsensitiveCompare(q) != .orderedSame }
        h.insert(q, at: 0)
        d.set(Array(h.prefix(60)), forKey: "askHistory")
    }
}

extension Notification.Name {
    static let typingFeelChanged = Notification.Name("typingFeelChanged")
}

/// Live copy of the setting for views.
@MainActor final class TypingFeelStore: ObservableObject {
    static let shared = TypingFeelStore()
    @Published var feel = TypingFeel.current
    private init() {
        NotificationCenter.default.addObserver(forName: .typingFeelChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TypingFeelStore.shared.feel = TypingFeel.current }
        }
    }
}

/// The question box's look as you type: glow, hop, ghost completion and the route chip. Shared by the cards and
/// the Settings preview, so the preview is exactly what a card does.
struct TypingDecor {
    /// How far along the glow is: grows over the first ~40 characters.
    static func fill(_ draft: String) -> Double { min(1, Double(draft.count) / 25) }
}

/// What's typed so far, with the ghost completion drawn after it in the same font.
struct GhostText: View {
    let draft: String
    let rest: String
    let size: Double
    var body: some View {
        (Text(draft).foregroundColor(.clear) + Text(rest).foregroundColor(Color.secondary.opacity(0.55)))
            .font(.system(size: size))
            .lineLimit(1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// "this page" or "web search": where the question being typed will most likely be answered from.
struct RouteChip: View {
    let scope: AskScope
    let accent: Color
    var size: Double = 15
    /// Just the icon, once the question needs the room.
    var compact = false
    @Environment(\.colorScheme) private var scheme
    private var tint: Color { scope == .screen ? accent : (scheme == .dark ? .teal : Color(red: 0.0, green: 0.45, blue: 0.48)) }
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: scope == .screen ? "doc.text" : "globe")
                .font(.system(size: size * 0.65, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
            if !compact {
                Text(scope == .screen ? "this page" : "web search")
                    .font(.system(size: size * 0.72, weight: .semibold))
                    .contentTransition(.interpolate)
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.14)))
        .animation(.snappy(duration: 0.25), value: scope)
        .fixedSize()
        .accessibilityLabel(scope == .screen ? "Will answer from this page" : "Will search the web")
    }
}

/// Glow and hop for the box, driven by the draft.
struct TypingGlow: ViewModifier {
    var radius: CGFloat = 10
    let draft: String
    let feel: TypingFeel
    let accent: Color
    let sent: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let f = feel.glow * TypingDecor.fill(draft)
        let rim = feel.glow * min(1, Double(draft.count) / 5)   // the rim fades in over the first few letters
        content
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(accent.opacity(0.2 * rim + 0.5 * f), lineWidth: 1))
            .shadow(color: accent.opacity(0.55 * f), radius: 2 + 10 * f)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: f)
            // A hop up on each key (moving, not scaling, so the text stays sharp).
            .phaseAnimator([false, true], trigger: draft.count) { v, up in
                v.offset(y: up && feel.bounce > 0 && !reduceMotion && !draft.isEmpty ? -1.5 * feel.bounce : 0)
            } animation: { up in up ? .spring(response: 0.08, dampingFraction: 0.5) : .spring(response: 0.25, dampingFraction: 0.6) }
            // On send: a flash of the accent that fades.
            .phaseAnimator([0.0, 1.0, 0.0], trigger: sent) { v, flash in
                v.overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(accent.opacity(0.22 * flash)).allowsHitTesting(false))
            } animation: { flash in flash == 1 ? .easeOut(duration: 0.08) : .easeOut(duration: 0.35) }
    }
}

enum TypingSounds {
    @MainActor private static var last = Date.distantPast
    /// A tick for a key: every key, or only at the end of a word. Nothing for deletes, pastes or completions.
    @MainActor static func key(_ old: String, _ new: String, feel: TypingFeel) {
        guard new.count == old.count + 1, let c = new.last, Date().timeIntervalSince(last) > 0.06 else { return }
        last = Date()
        switch feel.keySounds {
        case .off: return
        case .words: if c == " " || c == "?" { CardSounds.shared.play(.key(0)) }
        case .keys: CardSounds.shared.play(.key(Int(c.unicodeScalars.first!.value)))
        }
    }
}

/// Settings › Experience › Typing experience: presets, a control for each part, and a box to try it in.
struct TypingExperienceSection: View {
    @State private var feel = TypingFeel.current

    var body: some View {
        Section("Typing experience") {
            Picker("Style", selection: Binding(get: { feel.presetName }, set: { name in
                if let p = TypingFeel.presets.first(where: { $0.0 == name }) { feel = p.1.with(size: feel.size) }
            })) {
                ForEach(TypingFeel.presets, id: \.0) { Text($0.0).tag($0.0) }
                if feel.presetName == "Custom" { Text("Custom").tag("Custom") }
            }
            if let blurb = TypingFeel.blurbs[feel.presetName] {
                Text(blurb).font(.caption).foregroundStyle(.secondary)
            }
            TypingPreview(feel: feel)
            LabeledSlider(title: "Text size", value: $feel.size, range: 12...18, step: 0.5, low: "A", high: "A",
                          lowSize: 10, highSize: 15, readout: "\(feel.size.formatted(.number.precision(.fractionLength(0...1)))) pt")
            LabeledSlider(title: "Glow as you type", value: $feel.glow, range: 0...1, step: 0.05, low: "None", high: "Bright", readout: "")
            LabeledSlider(title: "Bounce on each key", value: $feel.bounce, range: 0...1, step: 0.05, low: "Still", high: "Bouncy", readout: "")
            Picker("Key sounds", selection: $feel.keySounds) {
                Text("Off").tag(TypingFeel.KeySounds.off)
                Text("At the end of each word").tag(TypingFeel.KeySounds.words)
                Text("Every key").tag(TypingFeel.KeySounds.keys)
            }
            Toggle("Chime when you send", isOn: $feel.sendSound)
            Toggle("Show where the answer will come from", isOn: $feel.hint)
            Text("While you type your first question, a chip says \"this page\" or \"web search\". It's a quick guess; the card decides when you send.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Finish questions as you type (→ or Tab)", isOn: $feel.ghost)
            HStack(alignment: .firstTextBaseline) {
                Text("Completes a suggested question, or one you've asked before once a couple of words match. Past questions stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear past questions") { UserDefaults.standard.removeObject(forKey: "askHistory") }
                    .controlSize(.small)
                    .disabled(TypingFeel.history.isEmpty)
            }
        }
        .onChange(of: feel) { TypingFeel.current = feel }
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let low: String
    let high: String
    var lowSize: CGFloat = 11
    var highSize: CGFloat = 11
    let readout: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(readout).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step) {
                EmptyView()
            } minimumValueLabel: {
                Text(low).font(.system(size: lowSize)).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text(high).font(.system(size: highSize)).foregroundStyle(.secondary)
            }
        }
    }
}

/// A question box that behaves like a card's, to type into while changing the settings.
struct TypingPreview: View {
    let feel: TypingFeel
    var initial = ""
    @State private var draft = ""
    @State private var sent = 0
    @State private var last: String?
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var accent: Color { PersonaStore.active.color }
    private static let page: CapturedContext = {
        var c = CapturedContext(appName: "Safari")
        c.windowTitle = "Nvidia unveils Rubin at GTC"
        c.hoveredSentence = "Huang said the Rubin platform will ship to cloud providers next year."
        c.pageText = "Nvidia unveils Rubin at GTC. Huang said the Rubin platform will ship to cloud providers next year, with NVLink 6 and the Vera CPU."
        return c
    }()
    private static let samples = ["When does Rubin ship to clouds?", "What is NVLink 6?", "What is Pasadena known for?"]

    private var scope: AskScope? {
        let q = TypingFeel.settled(draft).trimmed
        guard feel.hint, q.count >= 3 else { return nil }
        return AskScope.quick(q, context: Self.page) ?? .general
    }
    private var rest: String? { feel.ghost ? TypingFeel.ghost(for: draft, in: Self.samples, past: TypingFeel.history) : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                AcchaMark(size: 12.5 + (feel.size - 12.5) * 0.4, color: accent,
                          bounce: feel.bounce > 0 && !reduceMotion ? draft.count : 0)
                // Inside a Form a titled TextField becomes a label beside a right-aligned field, so the hint is a prompt.
                TextField("Try it", text: $draft, prompt: Text("Try “what is nvlink 6?”"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .textFieldStyle(.plain)
                    .lineLimit(1)
                    .font(.system(size: feel.size))
                    .tint(accent)
                    .focused($focused)
                    .background(alignment: .leading) { if let rest { GhostText(draft: draft, rest: rest, size: feel.size) } }
                    .onKeyPress(keys: [.tab, .rightArrow]) { _ in
                        guard let rest else { return .ignored }
                        draft += rest
                        return .handled
                    }
                    .accessibilityValue(rest.map { "Suggestion: \(draft)\($0). Press right arrow to accept." } ?? "")
                    .onSubmit {
                        guard !draft.trimmed.isEmpty else { return }
                        last = draft
                        sent += 1
                        if feel.sendSound { CardSounds.shared.play(.send) }
                        draft = ""
                    }
                if let scope { RouteChip(scope: scope, accent: accent, size: feel.size, compact: draft.count > 28).transition(.opacity) }
                Image(systemName: "return").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    .opacity(draft.isEmpty ? 0 : 1)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.045)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .modifier(TypingGlow(draft: draft, feel: feel, accent: accent, sent: sent))
            .animation(.easeOut(duration: 0.2), value: scope)
            .onChange(of: draft) { old, new in TypingSounds.key(old, new, feel: feel) }
            Text(last.map { "Sent: \($0)" } ?? "Type here to try it; nothing is sent. Try “who won the world cup?” for a web question.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 4)
        .onAppear { if draft.isEmpty { draft = initial } }
    }
}

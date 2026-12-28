import SwiftUI

/// A question typed into a card can be about what's on screen ("who wrote this?") or about anything else
/// ("what is pasadena?"). The first is answered with the screen; the second like a web search, without it.
enum AskScope: String {
    case screen, general

    /// Decided without a model when the words make it plain: a pointer at the screen ("this", "he", "the paper"),
    /// or a word of the question that's on the screen. nil when it's for the model to say.
    static func quick(_ question: String, context c: CapturedContext) -> AskScope? {
        if question == AskStarters.summarize { return .screen }
        let words = tokens(question)
        if words.isEmpty || words.contains(where: deictic.contains) { return .screen }
        let topic = words.filter { $0.count >= 3 && !stop.contains($0) }
        // Only instructions ("explain simply", "why does it matter") and no topic of its own: about the screen.
        if topic.isEmpty { return .screen }
        let screen = Set(tokens(screenText(c)))
        // Most of its topic words are on the screen ("how does diffusion work" on a page about diffusion).
        // One shared common word ("world" in "who won the world cup") isn't enough.
        let shared = topic.filter { screen.contains($0) || screen.contains(singular($0)) }.count
        if shared * 2 >= topic.count { return .screen }
        return nil
    }

    /// Asks the model, briefly and without web search. Anything but a clear GENERAL keeps the screen.
    static func classify(_ question: String, context c: CapturedContext, client: any LLMClient) async -> AskScope {
        let screen = String(screenText(c).prefix(1500))
        let user = """
            What's on my screen (excerpt):
            \"\"\"
            \(screen.isEmpty ? "(no text could be read)" : screen)
            \"\"\"

            My question: \(question)

            Is the question about something on that screen, or does it need the screen to be answered? \
            Reply SCREEN if so. Reply GENERAL if it is a question about something else that a web search would answer \
            on its own. Reply with the one word only.
            """
        var reply = ""
        var o: [String: Any] = ["max_tokens": 40]
        if client.model.hasPrefix("claude") { o["thinking"] = ["type": "disabled"]; o["output_config"] = ["effort": "low"] }
        do {
            try await client.stream(system: system, messages: [["role": "user", "content": user]], overrides: o) { e in
                if case .text(let t) = e { reply += t }
            }
        } catch {
            lensLog.error("ask scope failed: \(error.localizedDescription, privacy: .public)")
            return .screen
        }
        return parse(reply)
    }

    static func parse(_ reply: String) -> AskScope {
        let r = reply.uppercased()
        return r.contains("GENERAL") && !r.contains("SCREEN") ? .general : .screen
    }

    static let system = "You sort a user's question: is it about what is on their screen, or a general question? Answer with one word, SCREEN or GENERAL."

    // MARK: - Words

    static func screenText(_ c: CapturedContext) -> String {
        [c.selection, c.hoveredWord, c.hoveredSentence, c.elementText, c.windowTitle, c.pageText]
            .compactMap { $0 }.joined(separator: "\n")
    }

    static func tokens(_ s: String) -> [String] {
        s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    private static func singular(_ w: String) -> String {
        w.count > 3 && w.hasSuffix("s") && !w.hasSuffix("ss") ? String(w.dropLast()) : w
    }

    /// Words that point at what's on screen.
    static let deictic: Set<String> = [
        "this", "that", "these", "those", "it", "its", "here", "above", "below", "screen", "page", "article", "post",
        "paper", "email", "mail", "message", "tweet", "thread", "doc", "document", "video", "chart", "table", "code",
        "error", "he", "she", "they", "him", "her", "them", "his", "hers", "their", "author", "authors", "site", "website",
        "selected", "highlighted", "view", "screen's", "window", "tab", "word", "term", "sentence", "paragraph", "line", "mean", "means", "meaning",
    ]

    /// Question words and instructions: not a topic.
    static let stop: Set<String> = [
        "what", "whats", "who", "whos", "whom", "when", "where", "why", "which", "how", "is", "are", "was", "were", "be",
        "been", "do", "does", "did", "can", "could", "would", "should", "will", "shall", "may", "might", "must", "the",
        "and", "for", "with", "about", "from", "into", "you", "your", "me", "my", "mine", "our", "us", "we", "there",
        "any", "some", "more", "most", "much", "many", "very", "just", "also", "than", "then", "not", "but", "all",
        "explain", "summarize", "summarise", "summary", "simply", "simple", "simpler", "tell", "give", "show", "list",
        "describe", "define", "definition", "translate", "matter", "matters", "important", "detail", "details",
        "example", "examples", "like", "five", "eli5", "tldr", "short", "shorter", "briefly", "brief", "again",
        "please", "thanks", "ok", "okay", "else", "other", "difference", "between", "versus", "next", "now",
        "today", "good", "bad", "best", "better", "worth", "work", "works", "use", "used", "using", "get", "make",
        "know", "think", "say", "says", "said", "mean", "really", "actually", "kind", "sort", "type", "thing", "things",
    ]
}

/// Under the question: where its answer comes from, and a way to switch when that guess is wrong.
struct ScopeLine: View {
    let scope: AskScope
    let working: Bool
    /// The answer is about the screen, and web pages back it too.
    var alsoWeb = false
    let accent: Color
    let zoom: CGFloat
    let onSwitch: () -> Void
    @State private var hover = false

    private var web: Bool { scope == .general }
    private var status: String {
        Self.status(scope, working: working, alsoWeb: alsoWeb)
    }

    static func status(_ scope: AskScope, working: Bool, alsoWeb: Bool) -> String {
        switch (scope, working) {
        case (.general, true): "Searching the web…"
        case (.general, false): "From the web"
        case (.screen, true): "Reading this page…"
        case (.screen, false): alsoWeb ? "From this page and the web" : "From this page"
        }
    }
    private var other: String { web ? "Use this page" : "Search the web" }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: web ? "globe" : "doc.text")
                .font(.system(size: 10 * zoom, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(status)
                .font(.system(size: 11 * zoom, weight: .medium))
                .contentTransition(.opacity)
            Text("·").font(.system(size: 11 * zoom)).accessibilityHidden(true)
            Button {
                withAnimation(.snappy(duration: 0.2)) { onSwitch() }
            } label: {
                Text(other)
                    .font(.system(size: 11 * zoom, weight: .semibold))
                    .foregroundStyle(accent)
                    .underline(hover)
                    .padding(.vertical, 4).padding(.horizontal, 3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -4).padding(.horizontal, -3)
            .onHover { inside in
                hover = inside
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .help(web ? "Ask again using what's on screen" : "Ask again as a web search, without what's on screen")
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 12)
        .padding(.top, -4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(working ? status : "Answered f" + status.dropFirst())
        .accessibilityAction(named: other) { onSwitch() }
        .animation(.snappy(duration: 0.2), value: scope)
    }
}

import SwiftUI

/// After an answer: up to three questions the person is likely to ask next, from what was asked and answered so far.
/// Made by a second, small call (the term model: Haiku or the local model, no web search) once the answer is done,
/// so the answer itself streams exactly as before and a bad suggestion can never spoil it.
enum FollowUps {
    /// Settings › Experience (defaults `suggestFollowUps`).
    static var enabled: Bool { UserDefaults.standard.object(forKey: "suggestFollowUps") as? Bool ?? true }

    static let system = """
        You suggest what a curious reader would ask next. You never answer anything yourself. \
        Reply with up to three questions, one per line, or the single word NONE.
        """

    static func prompt(turns: [Turn], page: String?) -> String {
        var t = page.map { "They are reading: \($0)\n\n" } ?? ""
        for turn in turns.suffix(3) {
            if let q = turn.question { t += "They asked: \(q)\n" }
            t += "Answer:\n\(SourceLinks.plain(turn.markdown).prefix(2500))\n\n"
        }
        t += """
            Suggest up to three follow-up questions this person would most likely ask next.
            - Each one specific to the answer above (name the people, things or numbers in it), not generic like "Tell me more".
            - Not already answered above, and not yes/no.
            - Short: under 45 characters, written as they'd type it.
            - Fewer is better than weak ones. Reply NONE if the answer is complete as it is (a simple fact, a definition of an everyday word, a greeting, an error).
            One question per line, no numbers, bullets or quotes, nothing else.
            """
        return t
    }

    static func suggest(turns: [Turn], page: String?, client: any LLMClient) async -> [String] {
        var reply = ""
        var o: [String: Any] = ["max_tokens": 160]
        if client.model.hasPrefix("claude") { o["thinking"] = ["type": "disabled"]; o["output_config"] = ["effort": "low"] }
        do {
            try await client.stream(system: system, messages: [["role": "user", "content": prompt(turns: turns, page: page)]],
                                    overrides: o) { e in
                if case .text(let s) = e { reply += s }
            }
        } catch {
            return []
        }
        return parse(reply, asked: turns.compactMap(\.question))
    }

    /// Questions to offer on a fresh card, before anything is asked: what someone looking at this screen would want to know.
    static func screenPrompt(title: String?, page: String) -> String {
        """
        Someone is looking at this screen\(title.map { " (\"\($0)\")" } ?? "").
        Visible text:
        \(page.prefix(3000))

        Suggest up to two questions this person would most likely want answered about what they're looking at.
        - Specific to this screen (name the people, things or numbers on it), not generic like "What is this page about?" or "Summarize this".
        - Answerable, not yes/no. Short: under 45 characters, written as they'd type it.
        - Reply NONE if nothing here invites a question (a settings screen, a login page, a chat, an empty page, code you can't judge).
        One question per line, no numbers, bullets or quotes, nothing else.
        """
    }

    static func forScreen(title: String?, page: String, client: any LLMClient) async -> [String] {
        var reply = ""
        var o: [String: Any] = ["max_tokens": 120]
        if client.model.hasPrefix("claude") { o["thinking"] = ["type": "disabled"]; o["output_config"] = ["effort": "low"] }
        do {
            try await client.stream(system: system, messages: [["role": "user", "content": screenPrompt(title: title, page: page)]],
                                    overrides: o) { e in
                if case .text(let s) = e { reply += s }
            }
        } catch {
            return []
        }
        return Array(parse(reply).prefix(2))
    }

    /// The questions in a reply: list marks, numbers and quotes taken off; NONE, statements, repeats and
    /// questions already asked left out.
    static func parse(_ reply: String, asked: [String] = []) -> [String] {
        let seen = Set(asked.map(key))
        var out: [String] = []
        for raw in reply.components(separatedBy: .newlines) {
            // "1. ", "2) ", "- ", "• " and the like; "2026 plans…" keeps its year.
            var s = raw.replacingOccurrences(of: #"^\s*(?:[-•*·–—>#]+|\d{1,2}[.)])\s*"#, with: "", options: .regularExpression)
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’`*_ "))
            guard s.hasSuffix("?"), s.count >= 8, s.count <= 90, s.uppercased() != "NONE" else { continue }
            let k = key(s)
            guard !seen.contains(k), !out.contains(where: { key($0) == k }) else { continue }
            out.append(s)
            if out.count == 3 { break }
        }
        return out
    }

    private static func key(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// Right above the question box once an answer is done: the suggested next questions as chips in one or two rows, never more:
/// when they don't fit, the rows scroll sideways and fade at the edge there is more behind.
/// A click (or ⌘1–3, named in each chip's tooltip) asks one; typing hides them.
struct FollowUpSuggestions: View {
    @ObservedObject var vm: LensViewModel
    let accent: Color
    @Environment(\.cardZoom) private var z
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0
    /// Where the scrolling rows are, to fade the side with more behind it.
    @State private var content = CGRect.zero
    @State private var visible: CGFloat = 0

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }.padding(.horizontal, Self.margin)
            TwoRows(spacing: 6) { chips }.padding(.horizontal, Self.margin)
            ScrollView(.horizontal) {
                TwoRows(spacing: 6) { chips }
                    .padding(.horizontal, Self.margin)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { content = $0 }
            }
            .scrollIndicators(.never)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { visible = $0 }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(content.minX < -1 ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(content.maxX > visible + 1 ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggested questions")
        .onAppear {
            AccessibilityNotification.Announcement("\(vm.suggestions.count) suggested questions").post()
            for i in vm.suggestions.indices {
                withAnimation(.easeOut(duration: 0.22).delay(Double(i) * 0.04)) { shown = i + 1 }
            }
        }
    }

    private static let margin: CGFloat = 16

    private var chips: some View {
        ForEach(Array(vm.suggestions.enumerated()), id: \.element) { i, q in
            Chip(question: q, index: i, accent: accent, zoom: z) { vm.askSuggestion(i) }
                .opacity(i < shown ? 1 : 0)
                .offset(y: i < shown || reduceMotion ? 0 : 6)
        }
    }

    private struct Chip: View {
        let question: String
        let index: Int
        let accent: Color
        let zoom: CGFloat
        let action: () -> Void
        @State private var hover = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10 * zoom, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(question)
                        .font(.system(size: 12 * zoom))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minHeight: 26 * zoom)
                .background(RoundedRectangle(cornerRadius: 13 * zoom, style: .continuous).fill(Color.primary.opacity(hover ? 0.10 : 0.06)))
                .overlay(RoundedRectangle(cornerRadius: 13 * zoom, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help("\(question)  (⌘\(index + 1))")
            .accessibilityLabel("Ask: \(question)")
        }
    }
}

/// Two rows, filled in order: each view goes in the row that is shorter so far, so the first two start the rows.
struct TwoRows: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let f = Self.frames(subviews.map { $0.sizeThatFits(.unspecified) }, spacing: spacing)
        return CGSize(width: f.map(\.maxX).max() ?? 0, height: f.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, f) in zip(subviews, Self.frames(subviews.map { $0.sizeThatFits(.unspecified) }, spacing: spacing)) {
            v.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(f.size))
        }
    }

    static func frames(_ sizes: [CGSize], spacing: CGFloat) -> [CGRect] {
        let height = sizes.map(\.height).max() ?? 0
        var ends: [CGFloat] = [0, 0]
        return sizes.map { s in
            let row = ends[1] < ends[0] ? 1 : 0
            defer { ends[row] += s.width + spacing }
            return CGRect(x: ends[row], y: CGFloat(row) * (height + spacing), width: s.width, height: s.height)
        }
    }
}

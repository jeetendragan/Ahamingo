import SwiftUI

/// What the card opened on: the selected text, or what's at the pointer. Explaining it is the old lookup card.
struct Snip: Equatable {
    enum Kind { case selection, pointer }
    let kind: Kind
    /// The text to show: the selection, or the sentence (else element text) around the pointer.
    let text: String
    /// The word under the pointer, drawn in bold inside `text`.
    let word: String?

    /// nil when there's nothing to point to: no selection, no word, no text under the pointer.
    static func from(_ c: CapturedContext) -> Snip? {
        if let s = c.selection?.trimmed, !s.isEmpty { return Snip(kind: .selection, text: String(s.prefix(240)), word: nil) }
        let word = c.hoveredWord?.trimmed
        if let s = (c.hoveredSentence ?? c.elementText)?.trimmed, !s.isEmpty {
            return Snip(kind: .pointer, text: String(Self.around(word, in: s).prefix(240)), word: word)
        }
        if let w = word, !w.isEmpty { return Snip(kind: .pointer, text: w, word: w) }
        return nil
    }

    /// A long element text, cut to the part around the hovered word.
    private static func around(_ word: String?, in s: String) -> String {
        guard s.count > 200, let w = word, let r = s.range(of: w) else { return s }
        var start = s.index(r.lowerBound, offsetBy: -80, limitedBy: s.startIndex) ?? s.startIndex
        // Start on a whole word.
        if start > s.startIndex, let space = s[start..<r.lowerBound].firstIndex(where: \.isWhitespace) { start = s.index(after: space) }
        return (start > s.startIndex ? "…" : "") + s[start...]
    }
}

/// The choices of a fresh card. The highlighted one runs by itself after a short countdown.
enum SnipChoice: Equatable {
    case snip(Snip), summarize, question(String), type

    var key: String {
        switch self {
        case .snip: "snip"
        case .summarize: "summarize"
        case .question: "question"
        case .type: "type"
        }
    }
    /// Typing is never started for you.
    var counts: Bool { self != .type }

    static func menu(for c: CapturedContext) -> [SnipChoice] {
        (Snip.from(c).map { [.snip($0)] } ?? []) + [.summarize, .type]
    }
}

enum SnipCountdown {
    /// Seconds before the highlighted choice runs by itself. The 3-2-1 countdown is gone: a lookup
    /// explains at once and the ask card waits for a pick, so 0 here means nothing runs by itself.
    static let seconds: Double = 0
}

/// The card's body while it opens: Explain this · Summarize my view · Ask anything.
struct SnipMenuView: View {
    @ObservedObject var vm: LensViewModel
    let accent: Color
    @Environment(\.cardZoom) private var z
    /// Where the pointer first was: hover counts only once it has really moved (the card opens under it).
    @State private var start: CGPoint?
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if vm.menu.isEmpty {
                if vm.isReading { ForEach(0..<3, id: \.self) { _ in placeholder } }
            } else {
                ForEach(Array(vm.menu.enumerated()), id: \.offset) { i, choice in
                    SnipRow(choice: choice, on: i == vm.highlighted, progress: i == vm.highlighted ? vm.countdown : 0,
                            secondsLeft: vm.secondsLeft, counting: vm.counting && i == vm.highlighted,
                            accent: accent, zoom: z, page: vm.pageName,
                            paused: vm.paused, fired: vm.fired == i,
                            hover: { if armed { vm.pointerInMenu(true, row: i) } }, pick: { vm.choose(i) })
                }
                Text(vm.counting && !vm.paused ? "↩ go now · ↑↓ choose · esc stop · or just type" : "↩ go · ↑↓ choose · or just type")
                    .font(.system(size: 11 * z))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .padding(.leading, 2)
            }
        }
        .padding(.top, 6)
        .animation(.easeOut(duration: 0.2), value: vm.menu.count)
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                guard !armed else { return }
                if let s = start {
                    if hypot(p.x - s.x, p.y - s.y) > 4 { armed = true; vm.pointerInMenu(true) }
                } else { start = p }
            case .ended:
                start = nil
                if armed { armed = false; vm.pointerInMenu(false) }
            }
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(0.05))
            .frame(height: 52 * z)
    }
}

private struct SnipRow: View {
    let choice: SnipChoice
    let on: Bool
    let progress: Double
    let secondsLeft: Int
    let counting: Bool
    let accent: Color
    let zoom: CGFloat
    let page: String
    let paused: Bool
    let fired: Bool
    let hover: () -> Void
    let pick: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: pick) {
            HStack(alignment: .center, spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 13 * zoom, weight: .semibold))
                    .foregroundStyle(on ? accent : .secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 13.5 * zoom, weight: isQuestion ? .medium : .semibold))
                        if let tag {
                            Text(tag).font(.system(size: 10 * zoom, weight: .medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                    }
                    if hasSubtitle {
                    subtitle
                        .font(.system(size: 12 * zoom))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 6)
                if counting {
                    CountdownDial(progress: progress, n: secondsLeft, paused: paused, accent: accent, zoom: zoom, reduceMotion: reduceMotion)
                } else if on {
                    Image(systemName: "return").font(.system(size: 11 * zoom, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(on ? accent.opacity(scheme == .dark ? 0.16 : 0.10) : Color.primary.opacity(scheme == .dark ? 0.06 : 0.04))
                    // The countdown sweeps across the highlighted choice, left to right.
                    if counting, !reduceMotion {
                        GeometryReader { g in
                            let w = max(1, g.size.width * progress)
                            LinearGradient(stops: [.init(color: accent.opacity(0.16), location: 0),
                                                   .init(color: accent.opacity(0.16), location: max(0, 1 - 16 / w)),
                                                   .init(color: accent.opacity(0.02), location: 1)],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: w)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(on ? accent.opacity(0.55) : Color.primary.opacity(0.07), lineWidth: on ? 1 : 0.5))
            // The moment it runs: a flash of the accent and a little pop, in time with the sound.
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(accent.opacity(fired ? 0.28 : 0)))
            .scaleEffect(fired && !reduceMotion ? 1.025 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.5), value: fired)
            .animation(.easeOut(duration: 0.15), value: on)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { hover() } }
        .accessibilityLabel(accessibility)
        .accessibilityValue(counting && !paused ? "counting down, \(secondsLeft)" : "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var symbol: String {
        switch choice {
        case .snip(let s): s.kind == .selection ? "text.quote" : "cursorarrow.rays"
        case .summarize: "text.viewfinder"
        case .question: "questionmark.bubble"
        case .type: "keyboard"
        }
    }
    private var title: String {
        switch choice {
        case .snip: "Explain this"
        case .summarize: AskStarters.summarizeLabel
        case .question(let q): q
        case .type: "Ask anything"
        }
    }
    private var isQuestion: Bool {
        if case .question = choice { return true }
        return false
    }
    private var tag: String? {
        if case .snip(let s) = choice { return s.kind == .selection ? "your selection" : "at your pointer" }
        return nil
    }
    private var hasSubtitle: Bool {
        if case .question = choice { return false }
        return true
    }
    @ViewBuilder private var subtitle: some View {
        switch choice {
        case .snip(let s):
            if let w = s.word, s.text != w, let r = s.text.range(of: w) {
                Text("“") + Text(s.text[..<r.lowerBound]) + Text(s.text[r]).bold().foregroundColor(.primary)
                    + Text(s.text[r.upperBound...]) + Text("”")
            } else {
                Text("“\(s.text)”")
            }
        case .summarize: Text(page.isEmpty ? "The whole page in a few lines" : page)
        case .question: EmptyView()
        case .type: Text("About this page, or anything else (web search)")
        }
    }
    private var accessibility: String {
        switch choice {
        case .snip(let s): "Explain \(s.kind == .selection ? "the selected text" : "what's at the pointer"): \(s.text)"
        case .summarize: "Summarize my view"
        case .question(let q): "Ask: \(q)"
        case .type: "Ask anything: start typing"
        }
    }
}

/// 3, 2, 1 rolling down inside a ring that empties as the time runs out.
private struct CountdownDial: View {
    let progress: Double
    let n: Int
    let paused: Bool
    let accent: Color
    let zoom: CGFloat
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: 2)
            // Fills as the row fills; with reduced motion it moves a third at a time.
            Circle().trim(from: 0, to: reduceMotion ? Double(4 - n) / 3 : progress)
                .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if paused {
                Image(systemName: "pause.fill").font(.system(size: 8 * zoom, weight: .bold)).foregroundStyle(.secondary)
            } else {
                Text("\(n)")
                    .font(.system(size: 11 * zoom, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .opacity : .numericText(countsDown: true))
                    .animation(.snappy(duration: 0.3), value: n)
            }
        }
        .opacity(paused ? 0.6 : 1)
        // A small beat on each number, in time with its tick.
        .phaseAnimator([false, true], trigger: n) { v, beat in
            v.scaleEffect(beat && !reduceMotion && !paused ? 1.14 : 1)
        } animation: { beat in beat ? .spring(response: 0.12, dampingFraction: 0.5) : .easeOut(duration: 0.25) }
        .frame(width: 24 * zoom, height: 24 * zoom)
        .accessibilityHidden(true)
    }
}

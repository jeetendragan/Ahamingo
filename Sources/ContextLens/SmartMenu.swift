import AppKit
import SwiftUI

// The one-shortcut menu: a small panel by the pointer (or by the selection, when there is one) with the few
// things you most likely want to do. It opens with nothing highlighted and nothing ever runs by itself (auto-selecting
// the first option confused people): ↓ or Tab highlights the first, Return runs only a highlighted row. Guesses: SmartActions.swift.

@MainActor
final class SmartMenuModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        var action: SmartAction
        /// The model's first pick, when it came too late to move the rows around.
        var likely = false
        var id: String { action.key }
    }

    let cues: SmartCues
    @Published private(set) var rows: [Row]
    /// -1: nothing highlighted, which is how the menu opens.
    @Published var highlighted = -1
    @Published var draft = ""
    /// The model is still thinking about the order.
    @Published private(set) var thinking = false
    @Published private(set) var why: String?
    /// An earlier pick that looks like part of the same work: "Tightened text here 2 h ago".
    @Published private(set) var earlier: String?
    /// Who reordered the rows: shown on the Saw chip's tooltip.
    @Published private(set) var rankedBy: String?
    @Published var focusTick = 0
    private(set) var touched = false
    private let shownAt = Date()
    var run: ((SmartAction, String?) -> Void)?

    init(cues: SmartCues, actions: [SmartAction], earlier: String?) {
        self.cues = cues
        rows = actions.map { Row(action: $0) }
        self.earlier = earlier
    }

    func startThinking() { thinking = true }

    /// The model's verdict. Early and untouched: the rows take its order. Late, or the person is already choosing:
    /// nothing moves under them; its pick gets a small "likely" mark and its questions go at the end.
    func apply(_ v: SmartVerdict?, by model: String) {
        thinking = false
        guard let v else { return }
        rankedBy = model
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            why = v.why
            let fresh = v.questions.filter { q in !rows.contains { $0.action == .question(q) } }.map { Row(action: .question($0)) }
            // Most likely first, whenever it arrives, unless the person has started choosing (then nothing moves under them).
            if !touched {
                var ordered: [Row] = []
                for k in v.order { if let r = rows.first(where: { $0.id == k }) { ordered.append(r) } }
                ordered += rows.filter { r in !ordered.contains(r) }
                rows = Array(ordered.prefix(6)) + fresh
                rows = Array(rows.prefix(7))
            } else {
                if let top = v.order.first, let i = rows.firstIndex(where: { $0.id == top }), i != highlighted { rows[i].likely = true }
                rows = Array((rows + fresh).prefix(7))
            }
        }
    }

    func move(_ d: Int) {
        guard !rows.isEmpty else { return }
        touched = true
        highlighted = highlighted < 0 ? (d > 0 ? 0 : rows.count - 1) : (highlighted + d + rows.count) % rows.count
    }

    func hover(_ i: Int) {
        guard rows.indices.contains(i), i != highlighted else { return }
        touched = true
        highlighted = i
    }

    func pick(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        run?(rows[i].action, nil)
    }

    /// Return: the typed words, else the highlighted row; with neither, nothing.
    func submit() {
        let t = draft.trimmed
        if t.isEmpty { return pick(highlighted) }
        run?(Self.route(t, cues: cues), t)
    }

    /// Typed words: an instruction for editable text ("make it friendlier") edits it; anything else is a question.
    static func route(_ t: String, cues: SmartCues) -> SmartAction {
        // Things the box just does: math ("10/4 = ?") and "save this to notes" (QuickActions.swift).
        switch TypedIntent.read(t) {
        case .math: return .calc(t)
        case .note(let title): return .saveNote(title)
        case nil: break
        }
        guard cues.editable else { return .ask }
        let first = t.lowercased().split(separator: " ").first.map(String.init) ?? ""
        let verbs: Set<String> = ["make", "rewrite", "change", "shorten", "lengthen", "expand", "fix", "translate", "turn", "convert",
                                  "add", "remove", "drop", "cut", "simplify", "reword", "rephrase", "polish", "tighten", "format",
                                  "use", "say", "put", "replace", "correct", "improve", "sound", "write", "edit", "less", "more"]
        return verbs.contains(first) ? .editOwn : .ask
    }
}

struct SmartMenuView: View {
    @ObservedObject var vm: SmartMenuModel
    let onClose: () -> Void
    let onHeight: (CGFloat) -> Void
    /// Opens the previous lookups (CardHistory.swift).
    var onHistory: (() -> Void)? = nil
    static let width: CGFloat = 316
    /// The persona's colour, like the cards: flamingo unless you chose another.
    static var accent: Color { PersonaStore.active.color }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var start: CGPoint?
    @State private var armed = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            sawChip
            if let line = vm.why ?? vm.earlier {
                Text(line)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
            }
            VStack(spacing: 2) {
                ForEach(Array(vm.rows.enumerated()), id: \.element.id) { i, row in
                    rowView(i, row)
                }
            }
            .onContinuousHover { phase in
                // The menu opens under the pointer: hover counts once it has really moved.
                switch phase {
                case .active(let p):
                    if let s = start { if !armed, hypot(p.x - s.x, p.y - s.y) > 4 { armed = true } } else { start = p }
                case .ended: start = nil
                }
            }
            field
        }
        .padding(8)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GlassBackground()
            RadialGradient(colors: [Self.accent.opacity(scheme == .dark ? 0.22 : 0.10), .clear], center: .topLeading, startRadius: 0, endRadius: 260)
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.14 : 0.5), lineWidth: 1)
            shape.strokeBorder(Color.black.opacity(scheme == .dark ? 0.5 : 0.10), lineWidth: 0.5)
        }
        .background(GeometryReader { g in
            Color.clear.onAppear { onHeight(g.size.height) }.onChange(of: g.size.height) { _, h in onHeight(h) }
        })
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: vm.rows)
        .onAppear { focused = true }
        .onChange(of: vm.focusTick) { focused = true }
    }

    /// What Ahamingo looked at, so it's never a mystery. Hover for the whole list.
    private var sawChip: some View {
        HStack(spacing: 6) {
            Image(systemName: vm.cues.sawScreen ? "eye" : "text.viewfinder")
                .font(.system(size: 9.5, weight: .semibold))
            Text("Saw: \(vm.cues.sawLine)")
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if vm.thinking {
                ThinkingDots(color: Self.accent)
                    .help("Thinking about what you need…")
            }
            if let onHistory {
                Button(action: onHistory) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Previous chats (⌘Y)")
                .accessibilityLabel("Open previous chats")
            }
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 8).padding(.trailing, 2).padding(.vertical, 3)
        .background(Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.07 : 0.05)))
        .help(vm.cues.sawDetail + (vm.rankedBy.map { "\n\nOrder suggested by \($0)." } ?? "") + "\n\nNothing runs until you pick.")
    }

    private func rowView(_ i: Int, _ row: SmartMenuModel.Row) -> some View {
        let on = i == vm.highlighted
        return Button { vm.pick(i) } label: {
            HStack(spacing: 10) {
                KindGlyph(symbol: row.action.symbol, size: 12.5, weight: .semibold, color: on ? Self.accent : .secondary)
                    .frame(width: 18)
                Text(row.action.title(vm.cues))
                    .font(.system(size: 13, weight: row.action.isQuestionRow ? .regular : .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if row.likely {
                    Text("likely").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Self.accent)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Self.accent.opacity(0.14)))
                }
                Spacer(minLength: 4)
                if on {
                    Image(systemName: "return").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                } else if i < 9 {
                    Text("\(i + 1)").font(.system(size: 10.5, weight: .medium).monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(on ? Self.accent.opacity(scheme == .dark ? 0.18 : 0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0, armed { vm.hover(i) } }
        .accessibilityLabel(row.action.title(vm.cues))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var field: some View {
        HStack(spacing: 7) {
            UpdateMark { AcchaMark(size: 12.5, color: Self.accent.opacity(0.9)) }
            TextField("", text: $vm.draft, prompt: Text(vm.cues.editable ? "Ask, or say how to change it…" : "Ask anything…"))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit { vm.submit() }
            if !vm.draft.trimmed.isEmpty {
                let route = SmartMenuModel.route(vm.draft.trimmed, cues: vm.cues)
                if case .calc(let e) = route, let v = QuickMath.evaluate(e) {
                    // The answer, as you type: Return copies it.
                    Text("= " + QuickMath.format(v))
                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Self.accent)
                        .lineLimit(1)
                        .textSelection(.enabled)
                        .help("Return copies it")
                        .transition(.opacity)
                } else {
                    Text(route.fieldChip)
                        .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05)))
        .padding(.top, 2)
    }
}

private extension SmartAction {
    var isQuestionRow: Bool { if case .question = self { true } else { false } }
    /// What Return will do with the typed words.
    var fieldChip: String {
        switch self {
        case .editOwn: "edit"
        case .saveNote: "save to Notes"
        case .calc: "calculate"
        default: "ask"
        }
    }
}

/// Three dots that breathe while the model thinks.
private struct ThinkingDots: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(color)
                        .frame(width: 4, height: 4)
                        .opacity(reduceMotion ? 0.7 : 0.35 + 0.65 * max(0, sin(t * 5 - Double(i) * 0.7)))
                }
            }
        }
        .accessibilityLabel("Thinking")
    }
}

// MARK: - Controller

@MainActor
final class SmartEntry {
    private let lens: LensController
    private let editor: EditController
    private let openSettings: () -> Void
    private var panel: LensPanel?
    private var vm: SmartMenuModel?
    private var keyMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var rankTask: Task<Void, Never>?
    /// The card's model reading the screen ahead of a pick. Stopped when the pick isn't a card.
    private var warmTask: Task<Void, Never>?
    private var hangs = true
    private var opening = false
    /// What the press read, kept for whichever action is picked.
    private var ctx = CapturedContext()
    private var pid: pid_t = 0
    private var source: SourceKey?
    private var mouse = NSPoint.zero
    private var openedAt = Date()
    /// This menu in the interaction log (InteractionLog.swift), if that's on.
    private var log: LogContext?

    /// The previous lookups list, opened from the menu's clock button or ⌘Y.
    var history: HistoryController?
    /// "Copied 2.5", "Saved to Notes": what a quick action did, by the pointer.
    private let hud = TermHUD()

    private func openHistory() {
        guard let history else { return }
        let frame = panel?.frame
        close("history")
        history.toggle(near: frame)
    }

    init(lens: LensController, editor: EditController, openSettings: @escaping () -> Void) {
        self.lens = lens
        self.editor = editor
        self.openSettings = openSettings
    }

    var isOpen: Bool { panel != nil }
    var debugPanel: LensPanel? { panel }
    var debugState: [String: Any] {
        guard let vm else { return ["open": false] }
        return ["open": true, "rows": vm.rows.map { $0.action.key }, "highlighted": vm.highlighted, "why": vm.why ?? NSNull(),
                "saw": vm.cues.sawLine, "thinking": vm.thinking, "frame": panel.map { "\($0.frame)" } ?? ""]
    }

    /// `selected`: the text macOS handed over when "Ask Ahamingo" was picked from a right-click menu (RightClick.swift).
    /// The pointer is then where that menu item was, not on the text.
    func trigger(selected: String? = nil) {
        if panel != nil {
            close("again")
            if selected == nil { return }
        }
        guard !opening else { return }
        let mouse = NSEvent.mouseLocation
        let me = ProcessInfo.processInfo.processIdentifier
        // Picking our right-click item brings us forward; the app with the text still has the menu bar.
        let cameForward = selected != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == me
        let current = cameForward ? NSWorkspace.shared.menuBarOwningApplication : NSWorkspace.shared.frontmostApplication
        guard let front = current, front.processIdentifier != me || Tour.onPractice(mouse), !lens.covers(mouse) else {
            // Over our own cards and previews: look up what's selected there, as before.
            return lens.trigger(openSettings: openSettings)
        }
        guard AppSettings.shared.makeClient() != nil else { return openSettings() }
        opening = true
        let pid = front.processIdentifier, name = front.localizedName ?? "Unknown app", bundle = front.bundleIdentifier ?? ""
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let pointer = CGPoint(x: mouse.x, y: top - mouse.y)
        let ranker = SmartSettings.ranker, when = SmartSettings.when
        let wantShot = SmartSettings.screenshot && SmartSettings.rankerIsLocal && when != "never" && CGPreflightScreenCaptureAccess()
        // With a local model, the card's model starts reading the screen while the menu shows (LocalModel.prefill): that
        // needs the card's own picture now, not after the pick.
        let warm = AppSettings.shared.makeClient() as? OllamaClient
        let cardShot = warm != nil && AppSettings.shared.includeScreenshot && CGPreflightScreenCaptureAccess()
        let t0 = Date()
        Task {
            defer { opening = false }
            if cameForward { await RightClick.giveBack(front) }
            // From a right-click: find the selection first, and read around it instead of around the pointer.
            var given: EditTarget?, found: CGRect?
            if let selected {
                given = await Task.detached { EditCapture.probe(pid: pid, selection: selected) }.value
                if let given { found = await withTimeout(0.5) { await EditCapture.locate(given, near: pointer) } ?? nil }
            }
            let point = selected == nil ? pointer : RightClick.readingPoint(pointer: pointer, selection: found)
            // In parallel: the text, the window and tab, and a small picture for the model (never our own windows).
            async let shotTask: Data? = wantShot || cardShot ? ScreenSnapshot.capture(around: point) : nil
            async let placeTask = Task.detached { SourceTracker.current(pid: pid) }.value
            var ctx = await Task.detached { ContextCapture.captureText(at: point, frontPID: pid, frontName: name, selected: selected) }.value
            if selected != nil, found == nil { RightClick.forgetPointer(&ctx) }
            // Where the time to show the menu goes (smart_open's *Ms fields).
            func since() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
            var stages: [String: Any] = ["textMs": since()]
            if ctx.selection == nil, ctx.hoveredWord == nil, ctx.elementText == nil, let hit = await ScreenOCR.text(at: point) {
                ctx.hoveredWord = hit.word
                ctx.hoveredSentence = hit.line
                ctx.elementText = hit.nearby
                ctx.wordSource = "ocr"
                stages["ocrMs"] = since()
            }
            ctx.cursorPoint = point
            let probe: EditTarget? = if selected != nil { given } else if let sel = ctx.selection, !sel.trimmed.isEmpty {
                await Task.detached { EditCapture.probe(pid: pid, selection: sel) }.value
            } else { nil }
            if probe != nil { stages["probeMs"] = since() }
            let shot = await shotTask
            let source = await placeTask
            stages["shotMs"] = since()
            guard ctx.hasAnyText || shot != nil else {
                // Nothing to read: the lookup card explains why (permissions, an app that hides its text).
                return lens.trigger(openSettings: openSettings)
            }
            if AppSettings.shared.includeScreenshot { ctx.screenshotJPEG = shot }
            var cues = SmartCues(ctx, bundle: bundle, editable: probe?.place == .editable)
            cues.sawScreen = wantShot && shot != nil && ranker != "off" && when != "never"

            // The instant guess: the cues, nudged by what you picked in places like this before.
            let boosts = SmartHistory.shared.boosts(for: cues)
            let lookups = CardHistory.shared.related(to: cues)
            var scored = SmartGuess.candidates(cues) + SmartGuess.resume(lookups)
            for i in scored.indices { scored[i].score += boosts[historyKey(scored[i].action)] ?? 0 }
            scored.sort { $0.score > $1.score }
            let related = SmartHistory.shared.related(to: cues)
            let earlier = related.map { Self.describe($0.0) }
            let actions = Array(scored.prefix(6).map(\.action))
            ctx.logMenu = nil
            let log = LogContext(ctx)
            log.screenshot = shot
            log.fields["editable"] = cues.editable
            log.fields["pageKind"] = cues.kind.rawValue
            if let code = cues.code { log.fields["code"] = code }
            ctx.logMenu = log.session
            self.log = log
            let vm = SmartMenuModel(cues: cues, actions: actions, earlier: earlier.map { "Last time here: \($0)" })
            vm.run = { [weak self] a, typed in self?.run(a, typed: typed) }
            self.vm = vm
            self.ctx = ctx
            self.pid = pid
            self.source = source
            self.mouse = mouse

            // Where: around the selection when there is one, else by the pointer.
            var anchor = found
            if selected == nil, let probe, ctx.selection != nil {
                anchor = await withTimeout(0.5) { await EditCapture.locate(probe, near: point) } ?? nil
                stages["locateMs"] = since()
            }
            if let anchor {   // the card opened from here goes beside the selection too
                ctx.reading = ReadingSpot(selection: anchor, column: ctx.reading?.column ?? probe?.field, window: ctx.reading?.window ?? probe?.window)
                self.ctx = ctx
            }
            if let warm {
                let system = Prompt.system(at: ctx.capturedAt) + PersonaStore.active.promptLine, content = Prompt.userContent(for: ctx)
                warmTask = Task.detached { await warm.prefill(system: system, messages: [["role": "user", "content": content]]) }
            }
            show(near: anchor, mouse: mouse, chars: ctx.selection?.count ?? 0)
            openedAt = Date()
            lensLog.notice("smart: opened in \(Int(Date().timeIntervalSince(t0) * 1000))ms kind=\(cues.kind.rawValue, privacy: .public) sel=\(cues.words) editable=\(cues.editable) anchored=\(anchor != nil) rows=\(actions.map(\.key).joined(separator: ","), privacy: .public)")
            Metrics.shared.record("smart_open", ["kind": cues.kind.rawValue, "app": cues.app, "selection": cues.selection != nil,
                                                 "editable": cues.editable, "ms": Int(Date().timeIntervalSince(t0) * 1000),
                                                 "options": actions.map(\.key).joined(separator: ","),
                                                 "via": selected == nil ? "shortcut" : "right-click"].merging(stages) { a, _ in a })

            // The model, when the cues can't tell (or always, if Settings says so).
            let unsure = SmartGuess.unsure(scored)
                || (SmartSettings.rankerIsLocal && ((cues.selection == nil && cues.pageChars >= 200) || !lookups.isEmpty))
            guard ranker != "off", when == "always" || (when == "unsure" && unsure),
                  let client = SmartSettings.client()?.logged("menu-ranker", log) else { return }
            vm.startThinking()
            let page = ctx.pageText.map { String($0.prefix(900)) }
            let earlierLine = related.map { "they chose \"\($0.0.action)\" there \(Self.ago($0.0.at))" }
            let image = cues.sawScreen ? shot : nil
            let started = Date()
            rankTask = Task { [weak self] in
                let v = await SmartRanker.ask(cues, choices: actions, page: page, earlier: earlierLine,
                                                 lookups: lookups.map(\.0), image: image, client: client)
                guard let self, !Task.isCancelled, self.vm === vm else { return }
                lensLog.notice("smart: ranked in \(Int(Date().timeIntervalSince(started) * 1000))ms")
                vm.apply(v, by: client.model)
            }
        }
    }

    private func historyKey(_ a: SmartAction) -> String {
        if case .question = a { return "question" } else { return a.key }
    }

    private static func describe(_ e: SmartEvent) -> String {
        let what: String = switch e.action {
        case "explain": "explained"
        case "sum_sel", "sum_view": "summarized"
        case "translate": "translated"
        case "ask", "question": "asked about it"
        case "edit_own": "edited in your words"
        case "link": "opened a link"
        case "code:explain": "explained code"
        case "code:review": "checked code for bugs"
        case "code:fix": "fixed code"
        case "code:complete": "finished code"
        case "continue": "picked up an earlier lookup"
        case "calc": "did a quick sum"
        case "note": "saved it to Notes"
        default: e.action.hasPrefix("edit:")
            ? "used \(EditPreset.current.first { "edit:" + $0.id == e.action }?.name ?? "an edit")" : e.action
        }
        return "\(what), \(ago(e.at))"
    }

    private static func ago(_ d: Date) -> String {
        let m = Int(Date().timeIntervalSince(d) / 60)
        return m < 1 ? "just now" : m < 60 ? "\(m) min ago" : m < 1440 ? "\(m / 60) h ago" : "\(m / 1440) d ago"
    }

    /// The menu as it was when it closed: what it offered, best first, and what was picked.
    private func logMenu(choice: String, _ more: [String: Any]) {
        guard let vm, let log, InteractionLog.shared.enabled else { return }
        var f = more
        f.merge(["choice": choice, "options": vm.rows.map { ["key": $0.action.key, "label": $0.action.hint(vm.cues)] },
                 "rankedBy": vm.rankedBy ?? "", "guessedWhy": vm.why ?? "", "ms": Int(Date().timeIntervalSince(openedAt) * 1000),
                 "settings": LogSettings.snapshot(), "build": LogSettings.build]) { _, new in new }
        InteractionLog.shared.write("menu", f, in: log)
    }

    // MARK: Running a choice

    private func run(_ a: SmartAction, typed: String?) {
        guard let vm else { return }
        let rank = vm.rows.firstIndex { $0.action == a } ?? -1
        SmartHistory.shared.record(a, cues: vm.cues)
        Metrics.shared.record("smart", ["choice": historyKey(a), "rank": rank, "typed": typed != nil,
                                        "ranked": vm.rankedBy != nil, "kind": vm.cues.kind.rawValue,
                                        "ms": Int(Date().timeIntervalSince(openedAt) * 1000)])
        lensLog.notice("smart: picked \(self.historyKey(a), privacy: .public) rank=\(rank) typed=\(typed != nil)")
        logMenu(choice: historyKey(a), ["rank": rank, "typed": typed ?? "", "picked": a.hint(vm.cues)])
        let ctx = ctx, pid = pid, source = source, mouse = mouse, log = log, cues = vm.cues
        if !a.opensCard { warmTask?.cancel() }
        warmTask = nil
        close("picked")
        // In the tour the text is in our own window: give it the keyboard back, so an edit reads its selection.
        if pid == ProcessInfo.processInfo.processIdentifier { TourWindow.shared.window?.makeKey() }
        let mine = Locale.current.localizedString(forLanguageCode: Locale.current.language.languageCode?.identifier ?? "en") ?? "English"
        switch a {
        case .explain:
            lens.open(ctx, .explain, at: mouse, origin: pid, source: source)
        case .summarizeSelection:
            lens.open(ctx, .screen("Summarize the selected text in a few short bullets."), at: mouse, origin: pid, source: source)
        case .summarizeView:
            lens.open(ctx, .ask(AskStarters.summarize), at: mouse, origin: pid, source: source)
        case .translate(let lang):
            lens.open(ctx, .screen("Translate the selected text from \(lang) into \(mine). Give the translation first, then a line on anything that doesn't carry over directly."),
                      at: mouse, origin: pid, source: source)
        case .question(let q):
            lens.open(ctx, .ask(q), at: mouse, origin: pid, source: source)
        case .ask:
            if let typed { lens.open(ctx, .ask(typed), at: mouse, origin: pid, source: source) }
            else { lens.open(ctx, .waitForQuestion, at: mouse, origin: pid, source: source) }
        case .edit(let p):
            // Picked as its chip, so the bar shows it chosen and Return puts the edit in place.
            Task {
                await editor.open(pid: pid, menu: ctx.logMenu) { e in
                    if let i = e.presets.firstIndex(where: { $0.id == p.id }) { e.pick(i) }
                    else { e.runOwn(instruction: p.instruction, label: p.name, id: "own") }
                }
            }
        case .editOwn:
            Task {
                await editor.open(pid: pid, menu: ctx.logMenu) { e in
                    e.highlighted = e.presets.count
                    e.typing = true
                    if let typed { e.draft = typed; e.submitDraft() }
                }
            }
        case .code(let task):
            let lang = vm.cues.code.map { $0 == "code" ? "" : $0 + " " } ?? ""
            switch task {
            case .explain:
                lens.open(ctx, .screen("Explain what this \(lang)code does, step by step, in plain words."), at: mouse, origin: pid, source: source)
            case .review:
                lens.open(ctx, .screen("Check this \(lang)code for syntax errors and bugs. For each problem: the line, what's wrong, and the fix. Then show the corrected code. If it's fine, say so in one line."),
                          at: mouse, origin: pid, source: source)
            case .fix, .complete:
                let instruction = task == .fix
                    ? "This is \(lang)code. Fix its syntax errors and bugs so it runs. Change nothing else: keep the names, style, indentation and comments."
                    : "This is unfinished \(lang)code. Finish it so it works: keep what's there exactly as it is and add what's missing (the body, closing brackets), in the same style and indentation."
                Task { await editor.open(pid: pid, menu: ctx.logMenu) { $0.runOwn(instruction: instruction, label: task == .fix ? "Fix the code" : "Finish the code", id: "code-" + task.rawValue) } }
            }
        case .resume(let card):
            lens.reopen(card, at: NSPoint(x: mouse.x + 10, y: mouse.y - 14))
        case .openLink(let url):
            lens.openLink(url, title: ctx.elementText ?? url.host ?? url.absoluteString, at: mouse, origin: pid, source: source, reading: ctx.reading)
        case .calc(let e):
            guard let v = QuickMath.evaluate(e) else { return }
            let plain = QuickMath.format(v, grouping: false)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(plain, forType: .string)
            hud.show("= \(QuickMath.format(v))  ·  copied", near: mouse, hideAfter: 1.6)
            Metrics.shared.record("quick", ["what": "calc"])
        case .saveNote(let given):
            saveNote(ctx, title: given, cues: cues, log: log, mouse: mouse)
        }
    }

    /// The selection (else the paragraph under the pointer) as a new note, titled by them or by the model.
    private func saveNote(_ ctx: CapturedContext, title given: String?, cues: SmartCues, log: LogContext?, mouse: NSPoint) {
        let near = ctx.elementText.flatMap { $0.count <= 1500 ? $0 : nil }
        let text = [ctx.selection, near, ctx.hoveredSentence].compactMap { $0?.trimmed }.first { !$0.isEmpty }
        guard let text else { return hud.show("Select the text to save first", near: mouse, hideAfter: 2) }
        hud.show("Saving to Notes…", near: mouse)
        let t0 = Date()
        Task {
            let client = (SmartSettings.client() ?? AppSettings.shared.makeTermClient())?.logged("note-title", log ?? LogContext())
            var title = given ?? ""
            if given == nil { title = await NotesSaver.title(for: text, client: client) }
            let body = NotesSaver.html(title: title, text: text, from: cues.title ?? cues.app, url: cues.url)
            let result = await NotesSaver.save(body: body)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            switch result {
            case .success:
                Tour.note(.noted)
                hud.show("Saved to Notes  ·  \(title.prefix(48))", near: mouse, hideAfter: 2.4)
                lensLog.notice("smart: saved a note in \(ms)ms (\(text.count) chars, titled by \(given != nil ? "you" : "model", privacy: .public))")
                Metrics.shared.record("quick", ["what": "note", "ms": ms, "typedTitle": given != nil])
            case .failure(.notAllowed):
                hud.show("Let Ahamingo use Notes: System Settings › Privacy & Security › Automation", near: mouse, hideAfter: 5)
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(u) }
                Metrics.shared.record("quick", ["what": "note", "error": "not_allowed"])
            case .failure(.failed(let why)):
                hud.show("Couldn't save to Notes: \(why.prefix(80))", near: mouse, hideAfter: 4)
                lensLog.error("smart: note failed: \(why, privacy: .public)")
                Metrics.shared.record("quick", ["what": "note", "error": "failed"])
            }
        }
    }

    // MARK: Window

    func close(_ why: String = "closed") {
        if why != "picked" { warmTask?.cancel(); warmTask = nil }
        rankTask?.cancel()
        rankTask = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        for o in observers { NotificationCenter.default.removeObserver(o); NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
        if why != "picked" { logMenu(choice: "none", ["why": why]) }
        log = nil
        if why != "picked", let vm { Metrics.shared.record("smart", ["choice": "none", "why": why, "kind": vm.cues.kind.rawValue]) }
        panel?.orderOut(nil)
        panel = nil
        vm = nil
    }

    private func show(near rect: CGRect?, mouse: NSPoint, chars: Int) {
        guard let vm else { return }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let size = NSSize(width: SmartMenuView.width, height: 220)
        let vf = screen(for: NSRect(origin: mouse, size: .zero))
        var origin: NSPoint
        if let rect {
            // Beside the selected text, never over it: below, else above (EditPlace decides, like the edit bar).
            let anchor = NSRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
            let spot = EditPlace.spot(for: anchor, in: vf, width: size.width, chars: chars)
            hangs = spot.side != .above
            origin = NSPoint(x: spot.x, y: hangs ? spot.edge - size.height : spot.edge)
        } else {
            // A little below and right of the pointer, so the word stays visible; flipped near the edges.
            hangs = true
            origin = NSPoint(x: mouse.x + 10, y: mouse.y - 14 - size.height)
            if origin.x + size.width > vf.maxX { origin.x = mouse.x - 10 - size.width }
            if origin.y < vf.minY { hangs = false; origin.y = mouse.y + 14 }
        }
        let p = makeCardPanel(size: size, glass: true)
        p.styleMask.remove(.resizable)
        p.minSize = NSSize(width: 100, height: 40)
        p.ownsKeys = true
        let host = NSHostingView(rootView: SmartMenuView(vm: vm, onClose: { [weak self] in self?.close("x") },
                                                         onHeight: { [weak self] in self?.resize($0) },
                                                         onHistory: history == nil ? nil : { [weak self] in self?.openHistory() }))
        host.sizingOptions = []
        p.contentView = host
        p.setFrame(NSRect(origin: clamp(origin, size, vf), size: size), display: true)
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; p.animator().alphaValue = 1 }
        panel = p
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.key(e) ?? false } ? nil : e
        }
        // Clicking anywhere else or switching apps puts it away: it's only there when you want it.
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.panel === p { self?.close("away") } }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.panel === p { self?.close("app") } }
        })
    }

    private func resize(_ height: CGFloat) {
        guard let panel, height > 20, abs(panel.frame.height - height) > 0.5 else { return }
        let f = panel.frame, size = NSSize(width: f.width, height: height)
        let origin = NSPoint(x: f.minX, y: hangs ? f.maxY - height : f.minY)
        panel.setFrame(NSRect(origin: clamp(origin, size, screen(for: f)), size: size), display: true)
        DispatchQueue.main.async { panel.invalidateShadow() }
    }

    private func screen(for r: NSRect) -> NSRect {
        (NSScreen.screens.first { $0.frame.intersects(r.insetBy(dx: -1, dy: -1)) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func clamp(_ o: NSPoint, _ s: NSSize, _ vf: NSRect) -> NSPoint {
        NSPoint(x: max(vf.minX, min(o.x, vf.maxX - s.width)), y: max(vf.minY, min(o.y, vf.maxY - s.height)))
    }

    private func key(_ e: NSEvent) -> Bool {
        guard let panel, e.window === panel, let vm else { return false }
        let empty = vm.draft.isEmpty
        switch Int(e.keyCode) {
        case 53:                                                    // Esc
            close("esc")
            return true
        case 125: vm.move(1); return true                           // ↓
        case 126: vm.move(-1); return true                          // ↑
        case 48: vm.move(e.modifierFlags.contains(.shift) ? -1 : 1); return true   // Tab
        case 36, 76: vm.submit(); return true                       // Return
        default: break
        }
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "y" { openHistory(); return true }
        // 1–9 pick a row: with ⌘ always, alone while nothing is typed.
        if let c = e.charactersIgnoringModifiers, let n = Int(c), (1...9).contains(n),
           e.modifierFlags.contains(.command) || (empty && e.modifierFlags.intersection([.option, .control]).isEmpty) {
            vm.pick(n - 1)
            return true
        }
        return false
    }
}

/// The value, or nil if it takes longer than `seconds`.
func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> T) async -> T? {
    await withTaskGroup(of: T?.self) { g in
        g.addTask { await work() }
        g.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
        let first = await g.next() ?? nil
        g.cancelAll()
        return first
    }
}

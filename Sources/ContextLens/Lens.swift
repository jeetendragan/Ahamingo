import AppKit
import SwiftUI

// MARK: - Model

struct Turn: Identifiable {
    let id = UUID()
    var question: String?
    var markdown = ""
}

struct Source: Identifiable, Hashable {
    var id: String { url }
    let url: String
    let title: String
    var domain: String {
        (URL(string: url)?.host ?? url).replacingOccurrences(of: "www.", with: "")
    }
}

@MainActor
final class LensViewModel: ObservableObject {
    @Published var turns: [Turn] = []
    @Published var status = ""
    @Published var isWorking = false
    @Published var error: String?
    @Published var sources: [Source] = []
    @Published var contextSummary = ""
    @Published var size = CardSize.small
    /// The list of previous chats over the card (small and medium)…
    @Published var chatsOpen = false
    /// …and beside it when almost full, which stays as you left it.
    @Published var chatsBeside = UserDefaults.standard.bool(forKey: "chatsBeside")
    let chats = HistoryModel()
    /// Set in the app's main window (MainScreen.swift): a chat there is never about the screen, and it asks for the AI
    /// when the question is sent, since Settings may have changed while the window was open.
    var windowClient: (() -> (any LLMClient)?)?

    /// The window's page for a new chat: the question box, with nothing read from the screen.
    func waitInWindow() {
        cancel()
        reading = false
        var c = CapturedContext()
        c.appName = "Ahamingo"
        context = c
        log = LogContext(session: savedID, c)
        subject = ""
        turns = [Turn()]
        contextSummary = "Ahamingo"
        opening = .ask
        mode = .ask
        metricsSource = "window"
        focusTick += 1
    }

    func focusBox() { focusTick += 1 }

    func toggleChats() {
        if size == .full {
            chatsBeside.toggle()
            UserDefaults.standard.set(chatsBeside, forKey: "chatsBeside")
        } else {
            chatsOpen.toggle()
        }
        if size == .full ? chatsBeside : chatsOpen {
            CardHistory.shared.load()
            chats.query = ""
            chats.highlighted = size == .full ? -1 : 0
            Metrics.shared.record("history_open", ["cards": CardHistory.shared.cards.count, "from": size == .full ? "beside" : "card"])
        } else {
            focusTick += 1
        }
    }

    // Ask mode (AskMode.swift): until the first words appear, a card can still become an answer to the user's own question.
    @Published private(set) var mode: CardMode = .explain
    /// What's in the question box. Typing while the explanation is on its way turns the card into a question.
    @Published var draft = "" {
        didSet {
            guard draft != oldValue else { return }
            if draft.trimmed.isEmpty {
                // Typed, then deleted it all: the menu and its countdown come back.
                if let set = typedAway, menu.isEmpty, choosing, !isWorking { typedAway = nil; reopenMenu(set) }
                return
            }
            if !menu.isEmpty { typedAway = (menu, highlighted); closeMenu() }   // typing picks "ask a question"
            if choosing { setMode(.ask) }
        }
    }

    // The snip card (SnipMenu.swift): Explain this · Summarize my view · Start typing, the highlighted one runs after a countdown.
    @Published private(set) var menu: [SnipChoice] = []
    @Published private(set) var highlighted = 0
    /// How far the countdown has run, 0 to 1.
    @Published private(set) var countdown = 0.0
    @Published private(set) var counting = false
    private var countdownTimer: Timer?
    private var countdownStart = Date()
    /// The number showing: 3, 2 or 1, whatever the speed.
    var secondsLeft: Int { min(3, max(1, Int((3 * (1 - countdown)).rounded(.up)))) }
    var isReading: Bool { reading }
    /// The window title, for "Summarize my view".
    var pageName: String { context?.windowTitle ?? "" }
    /// The text the card is about.
    @Published private(set) var subject = ""
    /// This conversation in the saved list (CardHistory.swift); a reopened card keeps its old one.
    private(set) var savedID = UUID()
    private var savedCreated = Date()
    /// This card in the interaction log (InteractionLog.swift), if that's on.
    private(set) lazy var log = LogContext(session: savedID)
    /// What was done with the answers, for the log.
    var signals = AnswerSignals()
    /// The last answer's line in the log, for a rating to point at.
    private var answerID: UUID?
    /// The last answer ended with something in it.
    @Published private(set) var ratable = false
    /// Thumbs up or down on the last answer: chosen while the feedback sheet is open, kept once it's sent (Feedback.swift).
    @Published private(set) var rating: Rating?
    /// The feedback being looked over; nil: the sheet is closed.
    @Published var outgoing: FeedbackDraft?
    @Published private(set) var feedbackState = FeedbackState.editing
    /// The texts the sheet started with, so one that was emptied keeps its place.
    private(set) var offered: Set<WritableKeyPath<FeedbackDraft, String>> = []
    var feedbackOpen: Bool { outgoing != nil }
    @Published private(set) var feedbackSent = false
    /// "Sent. Thank you!" shows for a moment.
    @Published private(set) var thanks = false
    /// How it's sent. Replaced by tests.
    var deliver: (FeedbackDraft) async throws -> Void = { try await FeedbackBox.send($0) }
    /// Notices from this run's searches, added to the answer when it finishes.
    @Published private(set) var notices: [String] = []
    /// A question asked before the card could take it: it's asked as soon as it can be.
    @Published private(set) var queued: String?
    /// How the card opens. The ask shortcut makes it wait for a question whatever Settings says.
    private(set) var opening = CardOpening.current
    /// Opened with the ask shortcut: just the summarize choice and the question box, no wut?/ask chips.
    private(set) var askShortcut = false
    /// Still reading the screen: nothing to send yet.
    private var reading = false
    private var context: CapturedContext?
    /// The run whose events count. A cancelled one can still deliver a few.
    private var runID = UUID()

    private var task: Task<Void, Never>?
    private var client: (any LLMClient)?
    private var history: [[String: Any]] = []
    /// The system prompt of this card's conversation: the card's, or the answer box's for a general question.
    private var system = Prompt.system + PersonaStore.active.promptLine
    /// Questions the person may ask next, shown under the last answer (FollowUps.swift).
    @Published private(set) var suggestions: [String] = []
    private var suggestTask: Task<Void, Never>?
    /// The person's photo, on a card about one (PersonPhoto.swift).
    @Published private(set) var photo: PersonPhoto?
    /// Finds it. Only cards on screen have one, so tests, renders and demos never ask Wikipedia.
    var photoFinder: PhotoFinder?
    /// A map, directions and pictures on a card about a place (Places.swift). Like the photo, only cards on screen look for them.
    @Published private(set) var place: PlaceInfo?
    var placeFinder: PlaceFinder?
    /// What the card's first question turned out to be about (nil: no question yet).
    private(set) var scope: AskScope?
    private var stopReason: String?
    private var searchResults: [Source] = []
    private var started = Date()
    private var firstSearchMs = -1, firstTextMs = -1, searches = 0
    private var usage = Usage()
    /// A run is in flight and hasn't been recorded in the health metrics yet.
    private var runOpen = false
    /// Where the lookup came from, for the health metrics: tap, underline, stacked or page.
    var metricsSource = "tap"
    /// At least one answer in this card finished with text.
    private(set) var answered = false
    /// Called once the answer ends (finished or failed). Used by the debug harness.
    var onDone: ((LensViewModel) -> Void)?
    /// Asking a follow-up by voice.
    let voice = VoiceFollowUp()

    init() {
        voice.onQuestion = { [weak self] q in self?.ask(q) }
        voice.hints = { [weak self] in VoiceHints.from(markdown: self?.turns.first?.markdown ?? "") }
    }

    /// `askFirst`: a card opened with the shortcut, which waits for a question if Settings says so.
    /// `ask`: opened with the ask shortcut, so it waits for a question (Tab still explains).
    func showReading(askFirst: Bool = false, ask: Bool = false) {
        cancel()
        if ask { opening = .ask; askShortcut = true }
        closeMenu()
        reading = true
        context = nil
        subject = ""
        photo = nil
        place = nil
        mode = (askFirst || ask) && opening == .ask ? .ask : .explain
        turns = [Turn()]
        sources = []
        error = nil
        contextSummary = "Reading the screen…"
        status = "Reading…"
        isWorking = true
    }

    func showError(_ message: String) {
        showError(message, kind: nil)
    }

    private func showError(_ message: String, kind: String?, status httpStatus: Int? = nil) {
        if runOpen { recordRun(outcome: "error", errorKind: kind ?? "other", status: httpStatus) }
        // A request that failed is in the log already; this is for what never got that far.
        if answerID == nil { InteractionLog.shared.write("card_error", ["message": message, "source": metricsSource], in: log) }
        reading = false
        isWorking = false
        status = ""
        if let q = queued { queued = nil; draft = q }   // give the question back
        error = message
        onDone?(self)
    }

    func start(context: CapturedContext, client: any LLMClient) {
        let waiting = queued
        cancel()
        photo = nil
        place = nil
        reading = false
        self.client = client
        self.context = context
        log = LogContext(session: savedID, context)
        let what = context.selection ?? context.hoveredSentence ?? context.hoveredWord ?? context.elementText
            ?? context.windowTitle.map { "This page: \($0)" } ?? ""
        subject = String(what.trimmed.prefix(300))
        turns = [Turn()]
        sources = []
        error = nil
        contextSummary = context.summaryLine
        if let waiting {
            askFirst(waiting, context)
        } else if askShortcut, mode == .ask {
            openMenu(SnipChoice.menu(for: context))
        } else if mode == .explain {
            explain(context, after: opening == .explain ? CardOpening.explainDelay : 0)
        }
    }

    /// What a card from the one-shortcut menu (SmartMenu.swift) starts with: the person already picked.
    enum Start {
        case explain
        /// A question, routed screen or web like a typed one.
        case ask(String)
        /// A question about the screen, always answered from it.
        case screen(String)
        /// The question box, focused.
        case waitForQuestion
    }

    /// Like `start`, but runs what was picked in the menu without a menu or countdown of its own.
    func begin(_ what: Start, context: CapturedContext, client: any LLMClient) {
        cancel()
        reading = false
        self.client = client
        self.context = context
        log = LogContext(session: savedID, context)
        let target = context.selection ?? context.hoveredSentence ?? context.hoveredWord ?? context.elementText
            ?? context.windowTitle.map { "This page: \($0)" } ?? ""
        subject = String(target.trimmed.prefix(300))
        turns = [Turn()]
        sources = []
        error = nil
        contextSummary = context.summaryLine
        switch what {
        case .explain:
            mode = .explain
            explain(context)
        case .ask(let q):
            askFirst(q, context)
        case .screen(let q):
            stopRun()
            mode = .ask
            turns = [Turn(question: q)]
            answerFirst(q, context, .screen)
        case .waitForQuestion:
            opening = .ask
            askShortcut = true
            mode = .ask
            isWorking = false
            status = ""
            focusTick += 1
        }
    }

    /// The card can still be either an explanation or an answer: no answer has begun to show.
    var choosing: Bool {
        guard opening != .explainOnly, turns.count == 1, turns[0].question == nil,
              turns[0].markdown.trimmed.isEmpty else { return false }
        return reading || context != nil
    }

    func setMode(_ m: CardMode) {
        guard choosing, m != mode else { return }
        mode = m
        error = nil
        guard !reading, let context else { return }   // start() goes by the mode
        stopRun()
        turns = [Turn()]
        sources = []
        if m == .explain { explain(context) }
    }

    // MARK: Snip menu

    /// The row that just ran, for its flash (cleared once the card moves on).
    @Published private(set) var fired: Int?
    private var lastTick = 0

    // Typing experience (TypingFeel.swift).
    /// Bumped on send, for the box's flash.
    @Published private(set) var sentTick = 0

    /// Where the question being typed would be answered from, while it's the card's first question.
    func routeGuess(_ draft: String) -> AskScope? {
        guard windowClient == nil, choosing, let context, draft.trimmed.count >= 3 else { return nil }
        let q = AskStarters.expand(draft.trimmed)
        return AskScope.quick(q, context: context) ?? .general
    }

    /// The ghost completion for the draft.
    func ghost(_ draft: String) -> String? {
        let menuQs = (menu + (typedAway?.0 ?? [])).compactMap { c -> String? in if case .question(let q) = c { return q } else { return nil } }
        return TypingFeel.ghost(for: draft, in: suggestions + menuQs, past: TypingFeel.history)
    }

    func acceptGhost() -> Bool {
        guard TypingFeel.current.ghost, let rest = ghost(draft) else { return false }
        draft += rest
        return true
    }

    /// The menu as it was when typing closed it, to bring back if the box is emptied again.
    private var typedAway: ([SnipChoice], Int)?

    private func reopenMenu(_ set: ([SnipChoice], Int)) {
        menu = set.0
        highlighted = min(set.1, menu.count - 1)
        fired = nil
        restartCountdown()
    }

    func openMenu(_ choices: [SnipChoice]) {
        typedAway = nil
        menu = choices
        highlighted = 0
        fired = nil
        CardSounds.shared.play(.open)
        restartCountdown()
        offerScreenQuestions()
    }

    /// Questions about the screen itself, added under "Summarize my view" when the fast model finds some.
    private func offerScreenQuestions() {
        guard FollowUps.enabled, let judge = AppSettings.shared.makeTermClient()?.logged("suggest-questions", log),
              let page = context?.pageText, page.count >= 200 else { return }
        let id = runID, title = context?.windowTitle
        suggestTask = Task { [weak self] in
            let found = await FollowUps.forScreen(title: title, page: page, client: judge)
            guard let self, !Task.isCancelled, self.runID == id, !self.menu.isEmpty, !found.isEmpty else { return }
            self.addQuestions(found)
        }
    }

    func addQuestions(_ qs: [String]) {
        guard let at = menu.firstIndex(of: .type) else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            menu.insert(contentsOf: qs.map { SnipChoice.question($0) }, at: at)
            if highlighted >= at { highlighted += qs.count }
        }
    }

    func closeMenu() {
        fired = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        counting = false
        countdown = 0
        menu = []
    }

    func highlight(_ i: Int) {
        guard menu.indices.contains(i), i != highlighted else { return }
        highlighted = i
        CardSounds.shared.play(.move)
        restartCountdown()
    }

    /// The pointer moved over the card: the person is choosing, so the countdown waits. Hover picks a row without running it.
    @Published private(set) var paused = false
    func pointerInMenu(_ inside: Bool, row: Int? = nil) {
        guard !menu.isEmpty else { return }
        if let row, menu.indices.contains(row), row != highlighted {
            highlighted = row
            CardSounds.shared.play(.move)
        }
        if inside {
            countdownTimer?.invalidate()
            paused = SnipCountdown.seconds > 0 && menu[highlighted].counts
            counting = paused
            if row != nil { countdown = 0 }
        } else if paused {
            paused = false
            // Back out of the card: carry on with a little time left.
            let seconds = SnipCountdown.seconds
            countdown = max(countdown, 1 - min(1.5, seconds) / seconds)
            resumeCountdown(seconds)
        }
    }

    func stopCountdown() {
        countdownTimer?.invalidate()
        counting = false
        paused = false
        countdown = 0
    }

    func moveHighlight(_ by: Int) {
        guard !menu.isEmpty else { return }
        highlight((highlighted + by + menu.count) % menu.count)
    }

    func choose(_ i: Int, auto: Bool = false) {
        guard menu.indices.contains(i), let context else { return }
        let choice = menu[i]
        // A beat of flash and pop before the card turns into the answer.
        if let f = fired, f != i { return }
        if fired == nil, choice != .type {
            fired = i
            countdownTimer?.invalidate()
            counting = false
            CardSounds.shared.play(.fire)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(160))
                guard let self, self.fired == i else { return }
                self.choose(i, auto: auto)
            }
            return
        }
        Metrics.shared.record("snip", ["choice": choice.key, "auto": auto, "options": menu.map(\.key).joined(separator: ",")])
        closeMenu()
        switch choice {
        case .snip: setMode(.explain)
        case .summarize: askFirst(AskStarters.summarize, context)
        case .question(let q): askFirst(q, context)
        case .type: focusTick += 1
        }
    }

    /// Bumped to put the cursor in the question box.
    @Published private(set) var focusTick = 0

    private func restartCountdown() {
        countdownTimer?.invalidate()
        countdown = 0
        paused = false
        let seconds = SnipCountdown.seconds
        // With VoiceOver on, nothing runs before the row has been read out.
        counting = seconds > 0 && menu.indices.contains(highlighted) && menu[highlighted].counts
            && !NSWorkspace.shared.isVoiceOverEnabled
        guard counting else { return }
        resumeCountdown(seconds)
    }

    private func resumeCountdown(_ seconds: Double) {
        countdownTimer?.invalidate()
        counting = true
        countdownStart = Date().addingTimeInterval(-countdown * seconds)
        lastTick = 0
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(seconds) }
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func tick(_ seconds: Double) {
        guard counting, !paused else { return }
        countdown = min(1, Date().timeIntervalSince(countdownStart) / seconds)
        if secondsLeft != lastTick, countdown < 1 {
            lastTick = secondsLeft
            CardSounds.shared.play(.count(secondsLeft))
        }
        if countdown >= 1 { choose(highlighted, auto: true) }
    }

    func toggleMode() { setMode(mode == .ask ? .explain : .ask) }

    private func explain(_ context: CapturedContext, after delay: Double = 0) {
        system = Prompt.system(at: context.capturedAt) + PersonaStore.active.promptLine
        scope = nil
        history = [["role": "user", "content": Prompt.userContent(for: context)]]
        guard delay > 0 else { return run() }
        isWorking = true
        status = PersonaStore.active.working
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.run() }
        }
    }

    /// The card's first answer is to the user's own question, in place of the explanation. A question about
    /// what's on screen is answered with it; any other question like a web search, without it (AskScope).
    private func askFirst(_ q: String, _ context: CapturedContext) {
        if !menu.isEmpty { closeMenu() }   // a question asked any way ends the menu
        typedAway = nil
        stopRun()
        mode = .ask
        error = nil
        sources = []
        turns = [Turn(question: q)]
        if windowClient != nil { return answerFirst(q, context, .general) }
        if let scope = AskScope.quick(q, context: context) { return answerFirst(q, context, scope) }
        guard let judge = AppSettings.shared.makeTermClient()?.logged("scope", log, ["question": q]) else { return answerFirst(q, context, .screen) }
        isWorking = true
        status = PersonaStore.active.working
        let id = UUID()
        runID = id
        task = Task { [weak self] in
            let scope = await AskScope.classify(q, context: context, client: judge)
            guard let self, self.runID == id, !Task.isCancelled else { return }
            self.answerFirst(q, context, scope)
        }
    }

    /// For --render-card: an answered question with its scope.
    func debugShowScoped(question: String, scope: AskScope, markdown: String) {
        self.scope = scope
        mode = .ask
        turns = [Turn(question: question, markdown: markdown)]
        sources = []
        isWorking = false
    }

    /// The guess was wrong: answer the first question again the other way (from the screen, or from the web).
    func switchScope() {
        guard let scope, let context, let q = turns.first?.question, turns.count == 1 else { return }
        signals.switchedScope += 1   // the guess was wrong
        stopRun()
        error = nil
        sources = []
        turns = [Turn(question: q)]
        answerFirst(q, context, scope == .screen ? .general : .screen)
    }

    private func answerFirst(_ q: String, _ context: CapturedContext, _ scope: AskScope) {
        lensLog.notice("ask scope: \(scope.rawValue, privacy: .public)")
        self.scope = scope
        system = (scope == .general ? Prompt.general : Prompt.system(at: context.capturedAt)) + PersonaStore.active.promptLine
        history = [["role": "user", "content": scope == .general
            ? Prompt.generalQuestion(q) : Prompt.userContent(for: context, question: q)]]
        run()
    }

    func ask(_ question: String) {
        var q = question.trimmed
        if let windowClient, choosing, !q.isEmpty {
            guard let now = windowClient() else {
                draft = q   // no AI set up: keep the question and show where to do that
                return openSettings(.ai)
            }
            client = now
        }
        if !q.isEmpty {
            sentTick += 1
            TypingFeel.remember(q)
            if TypingFeel.current.sendSound { CardSounds.shared.play(.send) }
        }
        if windowClient == nil, choosing, mode == .ask || reading { q = AskStarters.expand(q) }
        guard !q.isEmpty else { return }
        Tour.note(.ask)
        if reading {
            mode = .ask
            queued = q
            return
        }
        if let context, turns.count == 1, turns[0].markdown.trimmed.isEmpty, choosing || !isWorking {
            return askFirst(q, context)
        }
        if isWorking, opening != .explainOnly {
            queued = q
            return
        }
        guard !isWorking, let last = turns.last, !last.markdown.isEmpty else { return }
        history.append(["role": "assistant", "content": SearchNote.split(last.markdown).body])
        history.append(["role": "user", "content": q])
        turns.append(Turn(question: q))
        run()
    }

    var copyText: String {
        turns.map { t in (t.question.map { "Q: \($0)\n\n" } ?? "") + t.markdown }.joined(separator: "\n\n")
    }

    /// What the model read on each page, by address: where a preview of that page scrolls to.
    var quotes: [String: [String]] = [:]
    /// The link last hovered or clicked in this card, with its words and sentence.
    var pickedLink: (url: URL, label: String, sentence: String, at: Date)?

    /// Where a preview of `url` should open: the linked words just picked (or the first link to that page), and what the model read there.
    func focus(for url: URL) -> PageFocus? {
        var f = PageFocus(quotes: quotes[url.absoluteString] ?? [])
        if let p = pickedLink, p.url == url, Date().timeIntervalSince(p.at) < 5 {
            f.label = p.label; f.sentence = p.sentence
        } else if let t = turns.last(where: { t in SourceLinks.extract(from: t.markdown).contains { $0.url == url } }) {
            let plain = SourceLinks.plain(t.markdown)
            if let label = SourceLinks.extract(from: t.markdown).first(where: { $0.url == url })?.label {
                f.label = label
                f.sentence = PageFocus.sentence(in: plain, around: (plain as NSString).range(of: label))
            }
        }
        return f.isEmpty ? nil : f
    }

    /// The pages the answer's links can point at: what the search returned, in its numbered order, then pages Claude cited.
    var linkPool: [Source] {
        searchResults + sources.filter { s in !searchResults.contains { $0.url == s.url } }
    }

    /// A turn as the card shows it: while it streams, its links are checked as they arrive (finished turns were checked once, in `finish`).
    func shown(_ turn: Turn) -> String {
        guard isWorking, turn.id == turns.last?.id else { return MathText.tidy(SearchNote.split(turn.markdown).body) }
        return MathText.tidy(Ages.corrected(SourceLinks.resolve(turn.markdown, pool: linkPool, streaming: true)))
    }

    /// That the web search didn't work for this answer: shown above it, from its first words on.
    func searchNote(_ turn: Turn) -> String? {
        isWorking && turn.id == turns.last?.id ? notices.first : SearchNote.split(turn.markdown).note
    }

    /// Settles the last answer's links: checked against the search results, with site names linked when the model linked nothing.
    /// Pages it links to join the source chips.
    private func settleLinks() {
        guard let i = turns.indices.last, !turns[i].markdown.trimmed.isEmpty else { return }
        let pool = linkPool
        turns[i].markdown = Ages.corrected(SourceLinks.resolve(turns[i].markdown, pool: pool))
        for (_, url) in SourceLinks.extract(from: turns[i].markdown) where sources.count < 6 {
            let u = url.absoluteString
            guard !sources.contains(where: { $0.url == u }) else { continue }
            sources.append(pool.first { $0.url == u } ?? Source(url: u, title: url.host ?? u))
        }
    }

    func cancel() {
        closeMenu()
        clearSuggestions()
        stopRun(outcome: "cancelled")
        queued = nil
        voice.cancel()
        PersonaVoice.shared.stop()
        photoFinder?.stop()
        placeFinder?.stop()
    }

    private func stopRun(outcome: String = "switched") {
        if runOpen { recordRun(outcome: outcome) }
        if isWorking { keepNotice(); settleLinks() }
        runID = UUID()
        task?.cancel()
        task = nil
        isWorking = false
        status = ""
    }

    private func run() {
        clearFeedback()
        ratable = false
        answerID = nil
        signals.answeredAt = nil
        var about: [String: Any] = ["source": metricsSource, "turn": turns.count - 1]
        if let q = turns.last?.question { about["question"] = q }
        if let scope { about["scope"] = scope.rawValue }
        let kind = turns.count > 1 ? "follow-up" : turns.first?.question == nil ? "explain" : "ask"
        guard let client = client?.logged(kind, log, about, onStart: { [weak self] in self?.answerID = $0 }) else { return }
        isWorking = true
        status = PersonaStore.active.working
        started = Date()
        firstSearchMs = -1; firstTextMs = -1; searches = 0
        usage = Usage()
        runOpen = true
        stopReason = nil
        searchResults = []
        notices = []
        clearSuggestions()
        let messages = history
        let system = self.system
        let id = UUID()
        runID = id
        // A question may need more than one search (a page opened, other words): up to three more steps. An explanation keeps one.
        let q = turns.last?.question
        let steps = q != nil && q != AskStarters.summarize ? 3 : 0
        task = Task { [weak self] in
            do {
                try await SearchSteps.$allowed.withValue(steps) {
                    try await client.stream(system: system, messages: messages) { ev in
                        if self?.runID == id { self?.handle(ev) }
                    }
                }
                if self?.runID == id { self?.finish() }
            } catch is CancellationError {
            } catch let e as URLError where e.code == .cancelled {
            } catch {
                guard self?.runID == id else { return }
                self?.showError(error.localizedDescription, kind: ClaudeError.kind(of: error),
                                status: (error as? ClaudeError)?.status)
            }
        }
    }

    /// Kept with the answer as a note line ("_…_"), which the card shows above it.
    private func keepNotice() {
        if let n = notices.first, let i = turns.indices.last, !turns[i].markdown.trimmed.isEmpty { turns[i].markdown = SearchNote.add(n, to: turns[i].markdown) }
        notices = []
    }

    private func finish() {
        isWorking = false
        status = ""
        keepNotice()
        // No citations from the model: show the top pages the search found, so facts stay traceable.
        if sources.isEmpty { sources = Array(searchResults.prefix(4)) }
        settleLinks()
        findPhoto(done: true)
        findPlace()
        let empty = turns.last?.markdown.trimmed.isEmpty ?? true
        switch stopReason {
        case "refusal":
            error = "Claude declined to answer this one."
        case "max_tokens" where empty:
            error = "The answer ran out of room before it started. Try again, or pick a faster model in Settings."
        case "pause_turn" where empty:
            error = "The web search took too long. Try again."
        default:
            if empty { error = "No answer came back. Try again." }
        }
        let outcome: String
        switch stopReason {
        case "refusal": outcome = "refusal"
        case "max_tokens" where empty: outcome = "max_tokens"
        case "pause_turn" where empty: outcome = "pause_turn"
        default: outcome = empty ? "empty" : "ok"
        }
        if !empty { answered = true; ratable = true; signals.answeredAt = Date() }
        recordRun(outcome: outcome)
        if !empty, error == nil, let snap = snapshot() { CardHistory.shared.save(snap) }
        onDone?(self)
        if !empty, error == nil, queued == nil, let md = turns.last?.markdown { PersonaVoice.shared.answered(md) }
        if let q = queued { queued = nil; ask(q) } else if !empty, error == nil { suggestNext() }
    }

    /// The photo for a card about a person: searched for as soon as the name is there, shown once the whole card has been checked against it.
    private func findPhoto(done: Bool) {
        guard let photoFinder, photo == nil, turns.count == 1, let t = turns.first, t.question == nil,
              PersonPhotos.enabled, AppSettings.shared.webSearch else { return }
        photoFinder.update(t.markdown, known: linkPool.map(\.url), done: done) { [weak self] p in
            withAnimation(.easeOut(duration: 0.3)) { self?.photo = p }
        }
    }

    /// A map and pictures for a card about a place, once the card is done (the address is near its end).
    private func findPlace() {
        guard let placeFinder, place == nil, let t = turns.first, t.question == nil, Places.enabled, AppSettings.shared.webSearch else { return }
        placeFinder.update(t.markdown, pool: linkPool) { [weak self] p in
            withAnimation(.easeOut(duration: 0.3)) { self?.place = p }
        }
    }

    /// For --render-card.
    func debugPlace(_ p: PlaceInfo?) { place = p }

    /// For --render-card.
    func debugPhoto(_ p: PersonPhoto?) { photo = p }

    /// The conversation as it's kept on this Mac: what it was about, where, and every question and answer.
    func snapshot() -> SavedCard? {
        let kept = turns.filter { !$0.markdown.trimmed.isEmpty }
        guard !kept.isEmpty else { return nil }
        return SavedCard(id: savedID, created: savedCreated, updated: Date(),
                         app: context?.appName ?? restoredFrom?.app ?? "", window: context?.windowTitle ?? restoredFrom?.window,
                         url: context?.url ?? restoredFrom?.url, subject: subject,
                         turns: kept.map { .init(question: $0.question, markdown: $0.markdown) },
                         sources: sources.map { .init(url: $0.url, title: $0.title) }, scope: scope?.rawValue)
    }

    /// Where a reopened card came from (it has no screen context of its own).
    private var restoredFrom: SavedCard?

    /// Shows a saved conversation again; a follow-up carries it on, with the earlier turns as the history.
    func restore(_ c: SavedCard, client: any LLMClient) {
        // Leaving an answer half-way: keep what there is of it.
        let half = isWorking ? snapshot() : nil
        cancel()
        if let half { CardHistory.shared.save(half) }
        clearFeedback()
        ratable = false
        answerID = nil
        askShortcut = false
        opening = .explain
        reading = false
        restoredFrom = c
        savedID = c.id
        savedCreated = c.created
        self.client = client
        context = nil
        log = LogContext(session: c.id)
        log.fields = ["app": c.app, "window": c.window ?? "", "url": c.url ?? "", "selection": c.subject]
        subject = c.subject
        mode = .explain
        turns = c.turns.map { Turn(question: $0.question, markdown: $0.markdown) }
        sources = c.sources.map { Source(url: $0.url, title: $0.title) }
        error = nil
        isWorking = false
        status = ""
        answered = true
        metricsSource = "history"
        scope = c.scope.flatMap(AskScope.init(rawValue:))
        contextSummary = [c.host ?? c.app, c.created.formatted(date: .abbreviated, time: .shortened)].joined(separator: " · ")
        system = (scope == .general ? Prompt.general : Prompt.system) + PersonaStore.active.promptLine
        // The model sees what the card was about, then the conversation as it went.
        let place = [c.app, c.window.map { "“\($0)”" }, c.url].compactMap { $0 }.joined(separator: ", ")
        var h: [[String: Any]] = []
        for (i, t) in c.turns.enumerated() {
            var q = t.question ?? "Explain this."
            if i == 0, !(c.subject.isEmpty && c.window == nil && c.url == nil) { q = "Earlier, on my screen (\(place)), I looked at:\n\"\"\"\(c.subject)\"\"\"\n\n" + q }
            h.append(["role": "user", "content": q])
            h.append(["role": "assistant", "content": SearchNote.split(t.markdown).body])
        }
        history = h
        photo = nil
        self.place = nil
        findPlace()
        if let t = turns.first, t.question == nil, PersonPhotos.enabled, AppSettings.shared.webSearch {
            photoFinder?.update(t.markdown, known: sources.map(\.url), done: true) { [weak self] p in
                withAnimation(.easeOut(duration: 0.3)) { self?.photo = p }
            }
        }
    }

    /// Once an answer is done: what they'd likely ask next, from a small second call. Dropped if anything
    /// happened in the card meanwhile.
    private func suggestNext() {
        guard FollowUps.enabled, let judge = AppSettings.shared.makeTermClient()?.logged("suggest-next", log) else { return }
        let id = runID, now = turns, page = context?.windowTitle
        suggestTask = Task { [weak self] in
            let found = await FollowUps.suggest(turns: now, page: page, client: judge)
            guard let self, !Task.isCancelled, self.runID == id, !self.isWorking, self.turns.count == now.count else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.suggestions = found }
        }
    }

    func debugSuggest(_ s: [String]) { suggestions = s }
    func debugRate(_ r: Rating, about: String) { subject = about; ratable = true; rate(r) }
    func debugCountdown(_ p: Double, highlight i: Int = 0) {
        countdownTimer?.invalidate()
        highlighted = i
        counting = menu.indices.contains(i) && menu[i].counts
        countdown = p
    }

    func askSuggestion(_ i: Int) {
        guard suggestions.indices.contains(i), !isWorking else { return }
        let q = suggestions[i]
        signals.suggestionsPicked += 1
        Metrics.shared.record("suggestion", ["picked": i, "shown": suggestions.count])
        ask(q)
    }

    /// Thumbs can be given once there's an answer, and sent once.
    var canRate: Bool { !isWorking && ratable && !feedbackSent && !(turns.last?.markdown.trimmed.isEmpty ?? true) }

    /// A thumb opens the feedback sheet with everything that would be sent. Nothing is sent or kept until Send.
    func rate(_ r: Rating) {
        guard canRate, feedbackState != .sending, let turn = turns.last else { return }
        // A window's title isn't something they pointed at, and it can be private.
        let looked = subject.hasPrefix("This page: ") ? "" : subject
        let d = FeedbackDraft(rating: r, selected: looked, question: turn.question, answer: FeedbackDraft.readable(turn.markdown),
                              sources: sources.map { .init(url: $0.url, title: $0.title) }, model: client?.model ?? "unknown")
        offered = Set([\.selected, \.question, \.answer].filter { !d[keyPath: $0].trimmed.isEmpty })
        rating = r
        feedbackState = .editing
        outgoing = d
    }

    /// Cancel or Esc: the thumb is taken back and nothing is kept.
    func cancelFeedback() {
        guard feedbackState != .sending else { return }
        clearFeedback()
        focusTick += 1
    }

    func sendFeedback() {
        guard let draft = outgoing, feedbackState != .sending else { return }
        feedbackState = .sending
        let answer = answerID, session = savedID
        Task { [weak self, deliver] in
            var problem: String?
            do { try await deliver(draft) } catch { problem = error.localizedDescription }
            // It's been given, so the interaction log (if it's on) can have it too.
            if problem == nil, let answer {
                var f: [String: Any] = ["answer": answer.uuidString, "rating": draft.rating.rawValue]
                if let r = draft.reason { f["reason"] = r }
                if !draft.note.trimmed.isEmpty { f["note"] = draft.note.trimmed }
                if !draft.question.trimmed.isEmpty { f["question"] = draft.question }
                InteractionLog.shared.write("rating", f, session: session)
            }
            // The card may show something else by now.
            guard let self, self.feedbackState == .sending, self.outgoing == draft else { return }
            if let problem { self.feedbackState = .failed(problem); return }
            self.signals.ratings.append(draft.rating.rawValue)
            self.outgoing = nil
            self.feedbackState = .editing
            self.feedbackSent = true
            self.thanks = true
            self.focusTick += 1
            try? await Task.sleep(for: .seconds(2.5))
            self.thanks = false
        }
    }

    private func clearFeedback() {
        outgoing = nil
        rating = nil
        feedbackState = .editing
        feedbackSent = false
        thanks = false
    }

    private func clearSuggestions() {
        suggestTask?.cancel()
        suggestTask = nil
        suggestions = []
    }

    /// One finished (or failed, or abandoned) answer, for the Health pane.
    private func recordRun(outcome: String, errorKind: String? = nil, status: Int? = nil) {
        runOpen = false
        let model = client?.model ?? ""
        var f: [String: Any] = [
            "outcome": outcome, "model": model,
            "source": turns.count > 1 ? "follow-up" : metricsSource,
            "app": appName,
            "firstSearchMs": firstSearchMs, "firstTextMs": firstTextMs,
            "totalMs": Int(Date().timeIntervalSince(started) * 1000),
            "searches": searches, "sources": sources.count,
            "chars": turns.last?.markdown.count ?? 0,
            "cost": Pricing.cost(model: model, usage: usage),
        ]
        f.merge(usage.fields) { _, new in new }
        if let errorKind { f["errorKind"] = errorKind }
        if let status { f["status"] = status }
        if turns.first?.question != nil {
            f["mode"] = "ask"
            if let scope { f["scope"] = scope.rawValue }
        } else if let kind = Self.entityKind(in: turns.first?.markdown ?? "") { f["kind"] = kind }
        Metrics.shared.record("card", f)
    }

    /// The card went away: how it went, in one line.
    func logClosed(lifetimeMs: Int, pinned: Bool, previews: Int) {
        signals.previews = previews
        var f = signals.fields
        f.merge(["lifetimeMs": lifetimeMs, "pinned": pinned, "followUps": max(0, turns.count - 1), "answered": answered,
                 "stillWorking": isWorking, "source": metricsSource, "subject": subject]) { _, new in new }
        if let answerID { f["answer"] = answerID.uuidString }
        if let k = turns.first.flatMap({ Self.entityKind(in: $0.markdown) }) { f["entityKind"] = k }
        InteractionLog.shared.write("card_closed", f, session: savedID)
    }

    /// The app the lookup started in (from the context summary "App · “term”").
    private var appName: String {
        contextSummary.components(separatedBy: " · ").first ?? ""
    }

    /// The entity type from the card's "_type · identity_" line ("person", "company", …).
    nonisolated static func entityKind(in markdown: String) -> String? {
        for line in markdown.split(separator: "\n").prefix(4) {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("_") || l.hasPrefix("*") else { continue }
            let kind = CardContent.typeLine(l)[0].lowercased()
            if !kind.isEmpty, kind.count <= 24 { return kind }
        }
        return nil
    }

    private func handle(_ ev: StreamEvent) {
        guard !turns.isEmpty else { return }
        let i = turns.count - 1
        switch ev {
        case .text(let t):
            if firstTextMs < 0, !t.trimmed.isEmpty { firstTextMs = Int(Date().timeIntervalSince(started) * 1000) }
            turns[i].markdown += t
            status = "Writing…"
            if t.contains("\n") { findPhoto(done: false) }
        case .searching:
            // Anything written before a search is preamble; the card comes after.
            turns[i].markdown = ""
            searches += 1
            if firstSearchMs < 0 { firstSearchMs = Int(Date().timeIntervalSince(started) * 1000) }
            firstTextMs = -1   // text before a search is preamble
            status = "Searching the web…"
        case .stopped(let reason):
            stopReason = reason
            let n = turns[i].markdown.count, src = sources.count
            let total = Int(Date().timeIntervalSince(started) * 1000)
            lensLog.notice("stop_reason=\(reason, privacy: .public) sources=\(src) chars=\(n) timing: search1=\(self.firstSearchMs)ms searches=\(self.searches) firstText=\(self.firstTextMs)ms total=\(total)ms")
        case .step(let s):
            status = s
        case .notice(let s):
            if !notices.contains(s) { notices.append(s) }
        case .searchResult(let url, let title):
            if !searchResults.contains(where: { $0.url == url }) {
                searchResults.append(Source(url: url, title: title))
            }
        case .usage(let u):
            usage = u
        case .quote(let url, let text):
            if quotes[url, default: []].count < 8, !quotes[url, default: []].contains(text) { quotes[url, default: []].append(text) }
        case .citation(let url, let title):
            if sources.count < 6, !sources.contains(where: { $0.url == url }) {
                sources.append(Source(url: url, title: title))
            }
        }
    }
}

// MARK: - Panel

final class LensPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The edit bar handles its own keys, Esc included.
    var ownsKeys = false
    /// A full-screen page preview: AppKit would otherwise keep a titled panel below the menu bar and above the Dock.
    var coversScreen = false
    /// The level to go back to while the panel has stepped behind Settings (FloatingCards).
    var floatLevel: NSWindow.Level?

    /// The dimmed screen behind an almost-full card: shown, hidden and layered with it.
    var dim: CardDim? {
        didSet {
            oldValue?.orderOut(nil)
            if isVisible { orderDim() }
        }
    }
    /// An almost-full card isn't dragged around.
    var staysPut = false
    private func orderDim() {
        guard let dim else { return }
        dim.level = level
        dim.alphaValue = alphaValue
        dim.order(.below, relativeTo: windowNumber)
    }
    override var level: NSWindow.Level { didSet { if isVisible { orderDim() } } }
    override func orderOut(_ sender: Any?) { super.orderOut(sender); dim?.orderOut(nil) }
    override func orderFront(_ sender: Any?) { super.orderFront(sender); orderDim() }
    override func orderFrontRegardless() { super.orderFrontRegardless(); orderDim() }
    override func makeKeyAndOrderFront(_ sender: Any?) { super.makeKeyAndOrderFront(sender); orderDim() }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        coversScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    /// The header strip that moves the panel when dragged.
    weak var dragHandle: WindowDragArea.DragView?
    /// The part of the header without buttons: a double-click there changes the card's size.
    weak var doubleClick: DoubleClickArea.Area?
    private var grab: (mouse: NSPoint, origin: NSPoint)?
    private var dragging = false

    /// Moves the panel itself rather than with `performDrag`, so it doesn't depend on which SwiftUI view
    /// gets the click or on the panel being key. Clicks that don't move still reach the header's buttons.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            dragging = false
            grab = nil
            if event.clickCount == 2, let d = doubleClick, d.window === self, d.convert(d.bounds, to: nil).contains(event.locationInWindow) {
                d.action()
                return
            }
            // The header, and the strip above it: page previews have a hidden title bar there.
            if !staysPut, let h = dragHandle, h.window === self, event.locationInWindow.y >= h.convert(h.bounds, to: nil).minY {
                grab = (NSEvent.mouseLocation, frame.origin)
            }
        case .leftMouseDragged:
            guard let grab else { break }
            let now = NSEvent.mouseLocation
            let dx = now.x - grab.mouse.x, dy = now.y - grab.mouse.y
            if !dragging, hypot(dx, dy) > 3 {
                dragging = true
                dragHandle?.onDrag()
            }
            if dragging { setFrameOrigin(NSPoint(x: grab.origin.x + dx, y: grab.origin.y + dy)) }
            return
        case .leftMouseUp:
            let moved = dragging
            grab = nil
            dragging = false
            if moved {
                // Ends the click far from any button, so letting go after a drag doesn't press one.
                if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -9999, y: -9999),
                                               modifierFlags: [], timestamp: event.timestamp, windowNumber: windowNumber,
                                               context: nil, eventNumber: event.eventNumber, clickCount: 1, pressure: 0) {
                    super.sendEvent(up)
                }
                return
            }
        default: break
        }
        super.sendEvent(event)
    }
}

/// Cards float over every window, Settings included. While Settings is in use they step down to its level, right behind it,
/// and float again when it closes or another app comes forward. (Raising Settings instead would leave it over other apps.)
@MainActor
enum FloatingCards {
    static func lower(_ panels: [LensPanel]) {
        for p in panels where p.floatLevel == nil && p.level > .normal {
            p.floatLevel = p.level
            p.level = .normal
        }
    }

    static func restore(_ panels: [LensPanel]) {
        for p in panels {
            guard let level = p.floatLevel else { continue }
            p.floatLevel = nil
            p.level = level
        }
    }

    static var all: [LensPanel] { NSApp.windows.compactMap { $0 as? LensPanel } }
}

/// Anything that lives in the card stack.
@MainActor
protocol StackCard: AnyObject {
    var panel: LensPanel { get }
    var pinned: Bool { get set }
    /// The app the lookup started in.
    var originPID: pid_t? { get set }
    /// The window and tab the lookup started in: the card shows only while that place is in front.
    var source: SourceKey? { get set }
    func stop()
}

@MainActor
func makeCardPanel(size: NSSize, glass: Bool = false) -> LensPanel {
    // A glass card draws its own rounded, translucent body: the window itself is clear and borderless.
    let style: NSWindow.StyleMask = glass ? [.nonactivatingPanel, .borderless, .resizable]
                                          : [.nonactivatingPanel, .titled, .fullSizeContentView, .resizable]
    let panel = LensPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: style, backing: .buffered, defer: false)
    if glass {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 340, height: 260)
    }
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.isMovable = false   // LensPanel moves itself, by its header
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        panel.standardWindowButton(button)?.isHidden = true
    }
    return panel
}

/// One floating card: its panel and its conversation.
@MainActor
final class LensCard: StackCard {
    let vm = LensViewModel()
    let panel: LensPanel
    /// Set once the user drags the card: then it stays until closed (Esc / ×), even on outside clicks.
    var pinned = false
    var originPID: pid_t?
    let openedAt = Date()
    /// Pages previewed from this card's sources (for the health metrics).
    var previews = 0
    var source: SourceKey?

    init(size: NSSize, onClose: @escaping (StackCard) -> Void, onPreview: @escaping (LensCard, URL, String) -> Void) {
        panel = makeCardPanel(size: size, glass: true)
        panel.contentView = NSHostingView(rootView: LensView(vm: vm,
                                                             onClose: { [weak self] in if let self { onClose(self) } },
                                                             onDrag: { [weak self] in self?.dragged() },
                                                             onSize: { [weak self] in self?.setSize($0) },
                                                             onChats: { [weak self] in self?.vm.toggleChats() },
                                                             onPreview: { [weak self] url, title in
                                                                 if let self { onPreview(self, url, title) }
                                                             }))
        vm.photoFinder = PhotoFinder()
        vm.placeFinder = PlaceFinder()
        // The shadow follows the card's rounded shape once it has been drawn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak panel] in panel?.invalidateShadow() }
    }

    func stop() { vm.cancel() }

    /// What the card was opened beside, for growing away from it.
    var target: NSRect?
    /// Where it was at each size, to go back to. Dragging starts over.
    private var frames: [CardSize: NSRect] = [:]
    private var beforeFull = CardSize.small

    private func dragged() {
        pinned = true
        frames = [:]
    }

    func setSize(_ size: CardSize, animate: Bool = true) {
        let old = vm.size
        guard size != old, let screen = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        frames[old] = panel.frame
        // From almost full, the others are worked out from where the card was before.
        let from = old == .full ? frames[beforeFull] ?? panel.frame : panel.frame
        let frame: NSRect
        switch size {
        case .full:
            beforeFull = old
            frame = CardSizes.full(on: screen)
        case .small, .medium:
            frame = frames[size] ?? CardSizes.resized(from, to: size == .small ? CardSizes.small : CardSizes.medium,
                                                      target: target, screen: screen, moved: pinned)
        }
        vm.size = size
        vm.chatsOpen = false
        if size == .full, vm.chatsBeside { CardHistory.shared.load(); vm.chats.highlighted = -1 }
        panel.staysPut = size == .full
        panel.dim = size == .full ? CardDim(screen: (panel.screen ?? NSScreen.main)?.frame ?? screen) { [weak self] in self?.leaveFull() } : nil
        guard animate, !Motion.reduced, Motion.level >= 0.05 else {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
            return
        }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.26
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(frame, display: true)
        } completionHandler: { [weak panel] in
            MainActor.assumeIsolated { panel?.invalidateShadow() }
        }
    }

    /// Esc, or a click beside an almost-full card: back to the size and place it had.
    func leaveFull() {
        guard vm.size == .full else { return }
        setSize(beforeFull)
    }

    func zoom(to z: Double) { UserDefaults.standard.set(Zoom.clamp(z), forKey: "cardZoom") }
}

/// Manages a stack of cards. A lookup started from inside a card opens a new card cascaded on top of it;
/// a lookup started anywhere else replaces the cards that haven't been dragged.
@MainActor
final class LensController {
    private var cards: [StackCard] = [] {       // bottom → top
        didSet {
            // The welcome tour ticks its practice steps off from these.
            guard cards.count > oldValue.count, let top = cards.last else { return }
            if top is LensCard { Tour.note(.card) } else if top is WebCard { Tour.note(.preview) }
        }
    }
    /// An answer is being written in one of the cards.
    var answering: Bool { cards.contains { ($0 as? LensCard)?.vm.isWorking == true } }
    var unsent: Bool { cards.contains { ($0 as? LensCard)?.vm.draft.trimmed.isEmpty == false } }
    private let previewSize = NSSize(width: 560, height: 680)
    private var keyMonitor: Any?
    private var pinchMonitor: Any?
    private let panelSize = CardSizes.small
    private let cascade: CGFloat = 32
    private var activationObserver: NSObjectProtocol?
    private var followTimer: Timer?
    private var followInFlight = false

    init() {
        // Cards belong to the place where the lookup started (app → window → tab): hide them when the user
        // switches away, show them again on return. Clicking a card doesn't activate us, so it doesn't count.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.appActivated(pid) }
        }
    }

    private func appActivated(_ pid: pid_t) {
        guard pid != ProcessInfo.processInfo.processIdentifier else {
            // Back in our own window: its page previews return with it.
            for card in cards where card.originPID == pid && !card.panel.isVisible { card.panel.orderFront(nil) }
            return
        }
        // An almost-full card that belongs to no app (a reopened chat) gets out of the way.
        for card in cards.compactMap({ $0 as? LensCard }) where card.originPID == nil && card.vm.size == .full && card.panel.isVisible { card.leaveFull() }
        // Other app: hide at once. Same app: show only the cards of the window/tab that is in front.
        apply(pid: pid, current: nil)
        followTick()
    }

    /// Shows the cards whose source is what's in front now, hides the rest.
    /// `current == nil` means "we only know the app": cards of that app keep their state until we know more,
    /// except that cards from other apps hide.
    private func apply(pid: pid_t, current: SourceKey?) {
        for card in cards {
            let show: Bool
            if let origin = card.originPID {
                if origin != pid {
                    show = false
                } else if let current, let src = card.source {
                    show = current.matches(src)
                } else {
                    show = current != nil || card.panel.isVisible || card.source == nil
                }
            } else {
                show = true
            }
            if show, !card.panel.isVisible {
                card.panel.orderFront(nil)
                lensLog.notice("follow: show card (\(current?.brief ?? "app", privacy: .public))")
            } else if !show, card.panel.isVisible {
                card.panel.orderOut(nil)
                lensLog.notice("follow: hide card (\(current?.brief ?? "other app", privacy: .public))")
            }
        }
    }

    /// Watches the front window / tab while there are cards (tabs switch without any app activation).
    private func startFollowing() {
        guard followTimer == nil else { return }
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        followTimer = t
    }

    private func stopFollowing() {
        followTimer?.invalidate()
        followTimer = nil
    }

    private func followTick() {
        guard !cards.isEmpty else { return stopFollowing() }
        guard !followInFlight, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              front != ProcessInfo.processInfo.processIdentifier else { return }
        guard cards.contains(where: { $0.originPID == front && $0.source != nil }) else {
            return apply(pid: front, current: nil)
        }
        followInFlight = true
        Task {
            let now = await Task.detached { SourceTracker.current(pid: front) }.value
            followInFlight = false
            // Still the same app in front? (The user may have switched while we were reading.)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == front else { return }
            apply(pid: front, current: now)
        }
    }

    /// For the debug harness: each card's source and whether it is showing.
    func sourceDebug() -> [String: Any] {
        var r: [String: Any] = [:]
        for (i, c) in cards.enumerated() {
            let mode = (c as? LensCard).map { $0.vm.choosing ? " \($0.vm.mode)" : "" } ?? ""
            r["\(i)"] = "\(c.panel.isVisible ? "shown" : "hidden")\(mode) \(c.source?.description ?? "-")"
        }
        return r
    }

    /// `override` (top-left screen coordinates) and `captureOnly` come from the debug harness.
    /// `ask`: the ask shortcut, so the card waits for a question instead of explaining.
    func trigger(at override: CGPoint? = nil, captureOnly: Bool = false, ask: Bool = false, openSettings: @escaping () -> Void) {
        let debug = override != nil
        let settings = AppSettings.shared
        guard let client = settings.makeClient() else {
            openSettings()
            return
        }

        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let mouse = override.map { NSPoint(x: $0.x, y: primaryHeight - $0.y) }
            ?? NSEvent.mouseLocation                             // Cocoa: bottom-left origin
        let point = CGPoint(x: mouse.x, y: primaryHeight - mouse.y) // CG/AX: top-left origin
        let front = NSWorkspace.shared.frontmostApplication
        let frontPID = front?.processIdentifier
        let frontName = front?.localizedName ?? "Unknown app"
        let includeShot = settings.includeScreenshot

        // Pointing at one of our own cards? Then look up the text selected inside it.
        let under = cards.last { $0.panel.isVisible && $0.panel.frame.contains(mouse) }
        let parent = under as? LensCard
        let webUnder = under as? WebCard
        let origin = under?.originPID ?? frontPID
        let inheritedSource = under?.source
        // Where the lookup starts (window + tab), read alongside the text.
        let sourceTask: Task<SourceKey?, Never>? = under == nil
            ? frontPID.map { pid in Task.detached { SourceTracker.current(pid: pid) } } : nil

        let t0 = Date()
        Task {
            var ctx: CapturedContext
            if let parent {
                let atPoint = await Task.detached { ContextCapture.pointInfo(at: point) }.value
                ctx = captureFromCard(parent, point: point, atPoint: atPoint)
            } else if let webUnder {
                // Looking something up on a previewed page: ask the page itself, and keep the stack.
                if let fromPage = await webUnder.inspect(at: mouse) {
                    ctx = fromPage
                } else {
                    // Not scriptable (e.g. a PDF): accessibility, then copying the selection.
                    let me = ProcessInfo.processInfo.processIdentifier
                    ctx = await Task.detached {
                        ContextCapture.captureText(at: point, frontPID: me, frontName: "Ahamingo preview")
                    }.value
                }
                ctx.cursorPoint = point
            } else {
                // Read the text first, while nothing of ours covers the cursor.
                ctx = await Task.detached {
                    ContextCapture.captureText(at: point, frontPID: frontPID, frontName: frontName)
                }.value
            }
            var sourceKey = inheritedSource
            if let sourceTask { sourceKey = await sourceTask.value }
            if under == nil {
                lensLog.notice("source: \(sourceKey?.brief ?? "-", privacy: .public)")
                closeUnpinned(origin: origin, source: sourceKey)
            }

            if captureOnly {
                DebugHarness.report(ctx, outcome: "captured")
                return
            }
            let captureMs = Int(Date().timeIntervalSince(t0) * 1000)
            let source = ask ? "ask" : parent != nil ? "stacked" : webUnder != nil ? "page" : "tap"
            func recordCapture(_ outcome: String) {
                Metrics.shared.record("capture", [
                    "outcome": outcome, "ms": captureMs, "source": source, "app": ctx.appName,
                    "how": ctx.selection != nil ? "selection" : ctx.hoveredWord != nil ? "word"
                        : ctx.elementText != nil ? "element" : ctx.pageText != nil ? "page" : "none",
                    "wordSource": ctx.wordSource,
                ])
            }
            // Where the selection is, so the card goes beside it (the pointer may have moved on).
            if under == nil, let sel = ctx.selection, !sel.trimmed.isEmpty, let frontPID {
                let rect = await withTimeout(0.4) {
                    guard let probe = await Task.detached(operation: { EditCapture.probe(pid: frontPID, selection: sel) }).value else { return nil as CGRect? }
                    return await EditCapture.locate(probe, near: point)
                } ?? nil
                if let rect { ctx.reading = ReadingSpot(selection: rect, column: ctx.reading?.column, window: ctx.reading?.window) }
            }
            // A real hyperlink under the pointer, or text that is itself a URL (selected or hovered).
            // Asking: a question about the link is still a question, so no preview.
            let link = ask ? nil : (ctx.selection == nil ? ctx.linkURL : nil) ?? URLSniffer.url(for: ctx)
            if let link {
                recordCapture("link")
                if debug { DebugHarness.report(ctx, outcome: "preview", preview: link) }
                // Pointing at a hyperlink: open the page itself rather than a card about it.
                lensLog.notice("link: \(link.absoluteString, privacy: .public)")
                // In another app, with nothing selected: Settings can have links go to the browser; otherwise they open in a preview below.
                if under == nil, ctx.selection == nil, settings.linkOpening.usesBrowser(from: front, for: link) {
                    Self.openInBrowser(link, from: front)
                    return
                }
                let title = ctx.elementText ?? link.host ?? link.absoluteString
                if let parent {
                    self.preview(link, title: link.host ?? title, from: parent)   // beside the card it came from
                    return
                }
                self.openPreview(link, title: title, owner: nil, origin: origin, source: sourceKey,
                                 beside: NSRect(x: mouse.x - 1, y: mouse.y - 1, width: 2, height: 2), reading: ctx.reading)
                return
            }
            let card = LensCard(size: panelSize,
                                onClose: { [weak self] in self?.close($0) },
                                onPreview: { [weak self] in self?.preview($1, title: $2, from: $0) })
        card.vm.chats.open = { [weak self, weak card] in if let self, let card { self.show($0, in: card) } }
            card.originPID = origin
            card.vm.metricsSource = source
            card.source = sourceKey
            if debug {
                let captured = ctx
                card.vm.onDone = { DebugHarness.report(captured, outcome: "card", card: $0) }
            }
            cards.append(card)
            card.vm.showReading(askFirst: true, ask: ask)   // the lookup explains at once; the ask shortcut opens on the snip menu
            place(card, near: mouse, above: under, reading: ctx.reading)

            // Accessibility found nothing at the pointer (Chrome's embedded frames, canvases): read the screen there.
            // Our card is left out of the capture, so it can already show.
            let ocrTask: Task<ScreenOCR.Hit?, Never>? = under == nil && ctx.selection == nil
                && ctx.hoveredWord == nil && ctx.elementText == nil ? Task { await ScreenOCR.text(at: point) } : nil
            if includeShot && under == nil {
                ctx.screenshotJPEG = await ScreenSnapshot.capture(around: point)
            }
            if let hit = await ocrTask?.value {
                ctx.hoveredWord = hit.word
                ctx.hoveredSentence = hit.line
                ctx.elementText = hit.nearby
                ctx.wordSource = "ocr"
            }

            lensLog.notice("""
                capture: ax=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess()) \
                app=\(ctx.appName, privacy: .public) word=\(ctx.hoveredWord ?? "-", privacy: .public) \
                selection=\(ctx.selection?.count ?? 0) sentence=\(ctx.hoveredSentence?.count ?? 0) \
                element=\(ctx.elementText?.count ?? 0) page=\(ctx.pageText?.count ?? 0) \
                url=\(ctx.url ?? "-", privacy: .public) shot=\(ctx.screenshotJPEG?.count ?? 0) \
                stacked=\(under != nil) cards=\(self.cards.count)
                """)

            card.vm.log.read(ctx)   // for the errors below: start() makes its own
            if parent != nil && ctx.selection == nil && ctx.hoveredWord == nil {
                recordCapture("card-noword")
                card.vm.showError("Point at a word or select some text in the card, then press \(AppSettings.shared.shortcut.label) again.")
                return
            }
            guard ctx.hasAnyText || ctx.screenshotJPEG != nil else {
                recordCapture(AXIsProcessTrusted() ? "empty" : "no-ax")
                card.vm.showError(AXIsProcessTrusted()
                    ? "Couldn't read anything under the cursor. Try selecting the text first, or allow Screen Recording in Settings so Ahamingo can see apps that don't expose text."
                    : "Ahamingo needs the Accessibility permission to read text under your cursor. Open System Settings → Privacy & Security → Accessibility and turn on Ahamingo.")
                return
            }
            recordCapture("card")
            // A local model reads the screen while the card's menu counts down, so the explanation starts writing sooner.
            if let local = client as? OllamaClient {
                let system = Prompt.system(at: ctx.capturedAt) + PersonaStore.active.promptLine, content = Prompt.userContent(for: ctx)
                Task.detached { await local.prefill(system: system, messages: [["role": "user", "content": content]]) }
            }
            card.vm.start(context: ctx, client: client)
        }
    }

    /// Opens a link in the app in front if that's a browser, else in the default browser.
    private static func openInBrowser(_ url: URL, from front: NSRunningApplication?) {
        if let front, LinkOpening.isBrowser(front, for: url), let app = front.bundleURL {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens a card for a context that's already been read (an underlined term). `mouse` is in Cocoa coordinates.
    func lookup(_ ctx: CapturedContext, at mouse: NSPoint, origin: pid_t?, onDone: ((LensViewModel) -> Void)? = nil) {
        let settings = AppSettings.shared
        guard let client = settings.makeClient() else { return }
        let older = cards
        let card = LensCard(size: panelSize,
                            onClose: { [weak self] in self?.close($0) },
                            onPreview: { [weak self] in self?.preview($1, title: $2, from: $0) })
        card.vm.chats.open = { [weak self, weak card] in if let self, let card { self.show($0, in: card) } }
        card.originPID = origin
        card.vm.metricsSource = "underline"
        card.vm.onDone = onDone
        cards.append(card)
        card.vm.showReading()
        place(card, near: mouse, above: nil, reading: ctx.reading)
        lensLog.notice("term card: \(ctx.selection ?? "-", privacy: .public)")
        card.vm.start(context: ctx, client: client)
        // Tie it to the window and tab it came from, then clear the cards it replaces there.
        Task {
            let key: SourceKey? = if let origin { await Task.detached { SourceTracker.current(pid: origin) }.value } else { nil }
            card.source = key
            closeUnpinned(origin: origin, source: key, among: older)
        }
    }

    /// Opens a saved conversation as a card, top-left at `corner` (Cocoa coordinates).
    func reopen(_ saved: SavedCard, at corner: NSPoint) {
        guard let client = AppSettings.shared.makeClient() else { return }
        if let open = cards.compactMap({ $0 as? LensCard }).first(where: { $0.vm.savedID == saved.id }) {
            open.panel.makeKeyAndOrderFront(nil)   // already showing
            return
        }
        let card = LensCard(size: panelSize,
                            onClose: { [weak self] in self?.close($0) },
                            onPreview: { [weak self] in self?.preview($1, title: $2, from: $0) })
        card.vm.chats.open = { [weak self, weak card] in if let self, let card { self.show($0, in: card) } }
        card.pinned = true   // not tied to whatever is in front now, and a new lookup doesn't replace it
        cards.append(card)
        card.vm.restore(saved, client: client)
        let vf = (NSScreen.screens.first { NSMouseInRect(corner, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let x = min(max(corner.x, vf.minX), vf.maxX - panelSize.width)
        let y = min(max(corner.y - panelSize.height, vf.minY), vf.maxY - panelSize.height)
        card.panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: panelSize), display: true)
        card.panel.makeKeyAndOrderFront(nil)
        installMonitors()
        Metrics.shared.record("history_reopen", ["followUps": max(0, saved.turns.count - 1)])
    }

    /// A chat picked in a card's own list: it takes the place of the one showing, which is saved.
    private func show(_ saved: SavedCard, in card: LensCard) {
        if card.vm.chatsOpen { card.vm.toggleChats() }
        guard card.vm.savedID != saved.id, let client = AppSettings.shared.makeClient() else { return }
        for other in cards.compactMap({ $0 as? LensCard }) where other !== card && other.vm.savedID == saved.id { close(other) }
        for web in cards.compactMap({ $0 as? WebCard }) where web.owner === card && !web.pinned { close(web) }
        card.vm.restore(saved, client: client)
        Metrics.shared.record("history_reopen", ["followUps": max(0, saved.turns.count - 1), "from": "card"])
    }

    /// ⌘Y shows a card's previous chats. While you search them, arrows, Return and Esc are the list's.
    private func chatsKey(_ event: NSEvent) -> Bool {
        guard let card = cards.first(where: { $0.panel === event.window }) as? LensCard else { return false }
        let vm = card.vm, mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "y" { vm.toggleChats(); return true }
        guard mods.isEmpty else { return false }
        if vm.chatsOpen, event.keyCode == 53 { vm.toggleChats(); return true }
        guard vm.chatsOpen || (vm.size == .full && vm.chatsBeside), vm.chats.searching else { return false }
        switch event.keyCode {
        case 125: vm.chats.move(1)
        case 126: vm.chats.move(-1)
        case 36, 76: vm.chats.pick()
        case 53 where !vm.chats.query.isEmpty: vm.chats.query = ""
        default: return false
        }
        return true
    }

    /// One of our cards or previews is under this point (Cocoa coordinates).
    func covers(_ mouse: NSPoint) -> Bool {
        cards.contains { $0.panel.isVisible && $0.panel.frame.contains(mouse) }
    }

    /// Opens a card for a context the one-shortcut menu already read, starting with what was picked there.
    func open(_ ctx: CapturedContext, _ what: LensViewModel.Start, at mouse: NSPoint, origin: pid_t?, source: SourceKey?) {
        let settings = AppSettings.shared
        guard let client = settings.makeClient() else { return }
        closeUnpinned(origin: origin, source: source)
        let card = LensCard(size: panelSize,
                            onClose: { [weak self] in self?.close($0) },
                            onPreview: { [weak self] in self?.preview($1, title: $2, from: $0) })
        card.vm.chats.open = { [weak self, weak card] in if let self, let card { self.show($0, in: card) } }
        card.originPID = origin
        card.source = source
        card.vm.metricsSource = "smart"
        cards.append(card)
        card.vm.showReading()
        place(card, near: mouse, above: nil, reading: ctx.reading)
        var ctx = ctx
        Task {
            if ctx.screenshotJPEG == nil, settings.includeScreenshot {
                ctx.screenshotJPEG = await ScreenSnapshot.capture(around: ctx.cursorPoint)
            }
            card.vm.begin(what, context: ctx, client: client)
        }
    }

    /// Opens the link from the one-shortcut menu, the way the lookup shortcut would.
    func openLink(_ url: URL, title: String, at mouse: NSPoint, origin: pid_t?, source: SourceKey?, reading: ReadingSpot? = nil) {
        let front = NSWorkspace.shared.frontmostApplication
        if AppSettings.shared.linkOpening.usesBrowser(from: front, for: url) { return Self.openInBrowser(url, from: front) }
        openPreview(url, title: title, owner: nil, origin: origin, source: source,
                    beside: NSRect(x: mouse.x - 1, y: mouse.y - 1, width: 2, height: 2), reading: reading)
    }

    /// The card showing a lookup, if it's still open.
    func hasOpenCard(summary: String) -> Bool {
        cards.contains { ($0 as? LensCard)?.vm.contextSummary == summary && $0.panel.isVisible }
    }

    /// The selection inside one of our cards, with the card's own text as context.
    private func captureFromCard(_ card: LensCard, point: CGPoint, atPoint: CapturedContext) -> CapturedContext {
        var ctx = CapturedContext()
        ctx.cursorPoint = point
        ctx.appName = "Ahamingo"
        ctx.windowTitle = "Ahamingo card: \(card.vm.contextSummary)"
        let cardText = SourceLinks.plain(card.vm.copyText).trimmed
        if !cardText.isEmpty { ctx.pageText = String(cardText.prefix(4000)) }

        let selected = Clipboard.capture {
            let copy = #selector(NSText.copy(_:))
            if let responder = card.panel.firstResponder, responder.tryToPerform(copy, with: nil) { return }
            NSApp.sendAction(copy, to: nil, from: nil)
        }
        if let s = selected { ctx.selection = String(s.prefix(2000)) }

        // A citation link in the card: the hyperlink under the pointer, or a selection / hovered word
        // that matches a link's label (e.g. "Google Research"), opens the page instead of a new card.
        let links = MarkdownLinks.extract(from: card.vm.copyText)
        lensLog.notice("card links=\(links.count) axLink=\(atPoint.linkURL != nil) word=\(atPoint.hoveredWord ?? "-", privacy: .public) element=\(atPoint.elementText?.count ?? 0)")
        if let sel = ctx.selection?.trimmed.lowercased() {
            if let hit = links.first(where: { $0.label.lowercased() == sel }) {
                ctx.linkURL = hit.url
                ctx.selection = nil     // it's a link to open, not text to look up
            }
        } else if let u = atPoint.linkURL {
            ctx.linkURL = u
        } else if let line = atPoint.elementText {
            // The line under the pointer: its only link, or the link whose label holds the hovered word.
            let inLine = links.filter { line.contains($0.label) }
            if let w = atPoint.hoveredWord?.lowercased(),
               let hit = inLine.first(where: { $0.label.lowercased().contains(w) }) {
                ctx.linkURL = hit.url
            } else if inLine.count == 1, atPoint.hoveredWord == nil {
                ctx.linkURL = inLine[0].url
            }
        }
        // Nothing selected and no link: look up the word under the pointer, with its line as context.
        if ctx.selection == nil, ctx.linkURL == nil, let w = atPoint.hoveredWord {
            ctx.hoveredWord = w
            ctx.hoveredSentence = atPoint.hoveredSentence
            ctx.elementText = atPoint.elementText
        }
        return ctx
    }

    /// Opens a source link in a floating web panel beside the card it came from.
    func preview(_ url: URL, title: String, from owner: LensCard) {
        owner.previews += 1
        openPreview(url, title: title, owner: owner, origin: owner.originPID, source: owner.source,
                    beside: owner.panel.frame, focus: owner.vm.focus(for: url))
    }

    /// Opens a page in a floating web panel, beside `anchor` (a card's frame, or a small rect at the pointer).
    private func openPreview(_ url: URL, title: String, owner: LensCard?, origin: pid_t?, source: SourceKey?,
                             beside anchor: NSRect, reading: ReadingSpot? = nil, focus: PageFocus? = nil, fromWindow: Bool = false) {
        // Already open? Just bring it forward.
        if let owner, let existing = cards.compactMap({ $0 as? WebCard }).first(where: { $0.owner === owner && $0.url == url }) {
            existing.panel.orderFront(nil)
            return
        }
        // One preview per card: replace the previous one unless it was dragged.
        if let owner {
            for old in cards.compactMap({ $0 as? WebCard }) where old.owner === owner && !old.pinned { close(old) }
        }

        let web = WebCard(url: url, title: title, owner: owner, size: previewSize, focus: focus,
                          onClose: { [weak self] in self?.close($0) })
        web.originPID = origin
        web.fromWindow = fromWindow
        web.source = source
        cards.append(web)

        let of = anchor
        let vf = (NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let gap: CGFloat = 10
        var x = of.maxX + gap                                       // right of the card…
        if x + previewSize.width > vf.maxX { x = of.minX - gap - previewSize.width }  // …or left of it
        if x < vf.minX { x = of.minX + cascade }                    // …or cascaded on top
        var y = of.maxY - previewSize.height                        // top-aligned with the card
        x = min(max(x, vf.minX), vf.maxX - previewSize.width)
        y = min(max(y, vf.minY), vf.maxY - previewSize.height)
        var frame = NSRect(origin: NSPoint(x: x, y: y), size: previewSize)
        // From a page rather than a card: beside what you're reading, like a card.
        if owner == nil, let reading {
            frame = CardPlace.spot(for: reading, mouse: NSPoint(x: anchor.midX, y: anchor.midY), size: previewSize, least: 480, others: staying(but: web)).frame
        }
        // From an almost-full card: over its side column, so the answer stays readable.
        if let owner, owner.vm.size == .full { frame.origin.x = max(vf.minX, owner.panel.frame.maxX - previewSize.width - 16) }
        if fromWindow, !vf.isEmpty, frame.intersects(anchor) { frame.origin.x = vf.maxX - previewSize.width }   // no room beside it: over its right side
        web.panel.setFrame(frame, display: true)
        if owner != nil || fromWindow {
            web.panel.orderFront(nil)   // don't steal focus from the card you're reading
        } else {
            web.panel.makeKeyAndOrderFront(nil)   // opened by the hotkey: Esc should close it
        }
        installMonitors()
        Metrics.shared.record("preview", ["from": owner != nil ? "card" : "pointer"])
        InteractionLog.shared.write("preview", ["from": owner != nil ? "card" : "pointer", "url": url.absoluteString, "title": title],
                                    session: owner?.vm.savedID)
        lensLog.notice("preview: \(url.host ?? "-", privacy: .public)")
    }

    /// A page linked in the main window's chat, beside the window. It replaces the last one, and hides when you leave the app.
    func previewFromWindow(_ url: URL, title: String, focus: PageFocus?, beside frame: NSRect) {
        let mine = windowPreviews
        if let open = mine.first(where: { $0.url == url }) { open.panel.orderFront(nil); return }
        mine.forEach(close)
        openPreview(url, title: title, owner: nil, origin: ProcessInfo.processInfo.processIdentifier, source: nil,
                    beside: frame, focus: focus, fromWindow: true)
    }

    func closeWindowPreviews() { windowPreviews.forEach(close) }

    private var windowPreviews: [WebCard] {
        cards.compactMap { $0 as? WebCard }.filter { $0.fromWindow && !$0.pinned }
    }

    /// The floating card with this chat, now that the main window shows it.
    func closeCard(savedID: UUID) {
        for card in cards.compactMap({ $0 as? LensCard }) where card.vm.savedID == savedID { close(card) }
    }

    func close(_ card: StackCard) {
        if let lens = card as? LensCard {
            Metrics.shared.record("card_closed", [
                "lifetimeMs": Int(Date().timeIntervalSince(lens.openedAt) * 1000),
                "followUps": max(0, lens.vm.turns.count - 1),
                "pinned": lens.pinned, "previews": lens.previews,
                "answered": lens.vm.answered, "source": lens.vm.metricsSource,
            ])
            lens.vm.logClosed(lifetimeMs: Int(Date().timeIntervalSince(lens.openedAt) * 1000), pinned: lens.pinned, previews: lens.previews)
        }
        card.stop()
        card.panel.orderOut(nil)
        cards.removeAll { $0 === card }
        if let lens = card as? LensCard {
            for web in cards.compactMap({ $0 as? WebCard }) where web.owner === lens && !web.pinned { closeIfPresent(web) }
        }
        if let top = topmostVisible() {
            top.panel.makeKeyAndOrderFront(nil)   // so the next Esc closes it
        } else if !cards.isEmpty {
            // Only hidden cards from other apps remain; keep the Esc monitor for when they return.
        } else {
            removeMonitors()
        }
    }

    func closeAll() {
        for card in cards { close(card) }
    }

    /// Closes the undragged cards that belong to the same window/tab (leaves other tabs' and apps' cards alone).
    private func closeUnpinned(origin: pid_t?, source: SourceKey?, among some: [StackCard]? = nil) {
        for card in some ?? cards where !card.pinned && card.originPID == origin {
            if let a = card.source, let b = source, !a.matches(b) { continue }
            close(card)
        }
    }

    private func closeIfPresent(_ card: StackCard) {
        if cards.contains(where: { $0 === card }) { close(card) }
    }

    /// The frames of the other cards on screen, for a new one to keep off.
    private func staying(but new: StackCard) -> [NSRect] {
        cards.filter { $0 !== new && $0.panel.isVisible }.map(\.panel.frame)
    }

    private func place(_ card: LensCard, near mouse: NSPoint, above parent: StackCard?, reading: ReadingSpot?) {
        guard let parent else {
            let spot = CardPlace.spot(for: reading, mouse: mouse, size: panelSize, least: 400, others: staying(but: card))
            lensLog.notice("place: \(spot.side.rawValue, privacy: .public) of the \(reading?.selection != nil ? "selection" : "pointer", privacy: .public) column=\(reading?.column != nil)")
            card.panel.setFrame(spot.frame, display: true)
            card.target = spot.target
            card.panel.makeKeyAndOrderFront(nil)
            installMonitors()
            return
        }
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x: CGFloat, y: CGFloat

        // Cascade down-right from the card it came from, so the old one stays visible behind it.
        let pf = parent.panel.frame
        x = pf.minX + cascade
        y = pf.maxY - cascade - panelSize.height
        if x + panelSize.width > vf.maxX { x = pf.minX - cascade }
        if y < vf.minY { y = pf.minY + cascade }
        x = min(max(x, vf.minX), vf.maxX - panelSize.width)
        y = min(max(y, vf.minY), vf.maxY - panelSize.height)

        card.panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: panelSize), display: true)
        card.panel.makeKeyAndOrderFront(nil)
        installMonitors()
    }

    private func installMonitors() {
        startFollowing()
        installPinch()
        // Cards stay put when you click into or switch to other apps; only Esc, ×,
        // or a new lookup from outside the cards (which replaces undragged ones) closes them.
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if MainActor.assumeIsolated({ (event.window as? LensPanel)?.ownsKeys ?? false }) { return event }
                if MainActor.assumeIsolated({ self?.zoomKey(event) ?? false }) { return nil }
                if MainActor.assumeIsolated({ self?.previewKey(event) ?? false }) { return nil }
                if MainActor.assumeIsolated({ self?.sizeKey(event) ?? false }) { return nil }
                if MainActor.assumeIsolated({ self?.chatsKey(event) ?? false }) { return nil }
                if MainActor.assumeIsolated({ self?.askKey(event) ?? false }) { return nil }
                guard event.keyCode == 53 else { return event } // Esc
                Task { @MainActor in
                    guard let self else { return }
                    // Listening for a spoken follow-up? Esc stops that and keeps the card.
                    if let listening = self.cards.compactMap({ $0 as? LensCard }).first(where: { $0.vm.voice.isBusy }) {
                        listening.vm.voice.cancel()
                        return
                    }
                    // One layer per Esc: close whatever is on top on screen (a page preview opened from a card
                    // sits above it but never takes key, so the key window isn't the top layer).
                    self.closeTop()
                }
                return nil
            }
        }
    }

    /// ⌘+, ⌘− and ⌘0 zoom the card or preview under the pointer, else the one being typed in.
    private func zoomKey(_ event: NSEvent) -> Bool {
        guard let step = Zoom.step(for: event), let key = cards.first(where: { $0.panel === event.window }) else { return false }
        let rank = Self.screenOrder()
        let under = cards.filter { $0.panel.isVisible && $0.panel.frame.contains(NSEvent.mouseLocation) }
            .min { (rank[$0.panel.windowNumber] ?? Int.max) < (rank[$1.panel.windowNumber] ?? Int.max) }
        switch under ?? key {
        case let web as WebCard: web.zoom(step)
        case let lens as LensCard: lens.zoom(to: Zoom.after(Zoom.saved("cardZoom"), step))
        default: return false
        }
        return true
    }

    /// ⌘↑ makes the card you're in bigger, ⌘↓ smaller.
    private func sizeKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, [125, 126].contains(event.keyCode),
              let card = cards.first(where: { $0.panel === event.window }) as? LensCard else { return false }
        if let next = event.keyCode == 126 ? card.vm.size.bigger : card.vm.size.smaller { card.setSize(next) }
        return true
    }

    static func caretAtEnd(of text: String, in window: NSWindow?) -> Bool {
        guard let editor = window?.firstResponder as? NSTextView else { return false }
        let r = editor.selectedRange()
        return r.length == 0 && r.location == (editor.string as NSString).length
    }

    /// Ask mode's keys, while a fresh card can still be either: Tab switches, ⌘1 summarizes the screen.
    private func askKey(_ event: NSEvent) -> Bool {
        guard let card = cards.first(where: { $0.panel === event.window }) as? LensCard else { return false }
        // Feedback being given: Esc closes its sheet and not the card, and the rest of the keys just type.
        if card.vm.feedbackOpen {
            if event.keyCode == 53 { card.vm.cancelFeedback(); return true }
            return false
        }
        // ⌘1–3 ask a suggested follow-up once an answer is done.
        if !card.vm.choosing, !card.vm.suggestions.isEmpty, event.modifierFlags.intersection([.command, .option, .control]) == .command,
           let n = Int(event.charactersIgnoringModifiers ?? ""), card.vm.suggestions.indices.contains(n - 1) {
            card.vm.askSuggestion(n - 1)
            return true
        }
        // Tab, or → with the caret at the end, takes the ghost completion.
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, !card.vm.draft.isEmpty,
           event.keyCode == 48 || (event.keyCode == 124 && Self.caretAtEnd(of: card.vm.draft, in: event.window)),
           card.vm.acceptGhost() { return true }
        guard card.vm.choosing else { return false }
        if !card.vm.menu.isEmpty {
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            switch event.keyCode {
            case 126 where mods.isEmpty: card.vm.moveHighlight(-1); return true            // ↑
            case 125 where mods.isEmpty, 48 where mods.isEmpty: card.vm.moveHighlight(1); return true   // ↓, Tab
            case 48 where mods == .shift: card.vm.moveHighlight(-1); return true
            case 53 where card.vm.counting: card.vm.stopCountdown(); return true            // Esc: first stops the countdown
            case 36 where card.vm.draft.isEmpty, 76 where card.vm.draft.isEmpty: card.vm.choose(card.vm.highlighted); return true   // ↩
            default:
                if mods == .command, let n = Int(event.charactersIgnoringModifiers ?? ""), card.vm.menu.indices.contains(n - 1) {
                    card.vm.choose(n - 1)
                    return true
                }
            }
            return false
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        if event.keyCode == 48, mods.isEmpty {
            card.vm.toggleMode()
            return true
        }
        if mods == .command, card.vm.mode == .ask, let n = Int(event.charactersIgnoringModifiers ?? ""),
           AskStarters.all.indices.contains(n - 1) {
            card.vm.ask(AskStarters.all[n - 1])
            return true
        }
        return false
    }

    /// Pinching over a card makes its text larger or smaller (pages zoom themselves).
    private func installPinch() {
        guard pinchMonitor == nil else { return }
        pinchMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let lens = self?.cards.first(where: { $0.panel === event.window }) as? LensCard else { return false }
                lens.zoom(to: Zoom.saved("cardZoom") * (1 + event.magnification))
                return true
            }
            return handled ? nil : event
        }
    }

    /// Esc: closes the top layer only. A full-screen preview goes back to its size first.
    func closeTop() {
        if let web = cards.compactMap({ $0 as? WebCard }).first(where: { $0.isFullScreen && $0.panel.isVisible }) {
            web.toggleFullScreen()
            return
        }
        guard let target = topmostVisible() else { return }
        if let lens = target as? LensCard, lens.vm.size == .full { lens.leaveFull() } else { close(target) }
    }

    /// ⌃⌘F full-screens the preview under the pointer, else the one in front; ⌘⇧C copies its address; ⌘[ and ⌘] go back and forward.
    private func previewKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        let fullScreen = mods == [.control, .command] && key == "f"
        let copy = mods == [.command, .shift] && key == "c"
        let back = mods == [.command] && key == "[", forward = mods == [.command] && key == "]"
        guard fullScreen || copy || back || forward else { return false }
        let previews = cards.compactMap { $0 as? WebCard }.filter { $0.panel.isVisible }
        guard !previews.isEmpty else { return false }
        let rank = Self.screenOrder()
        let target = previews.first { $0.panel.frame.contains(NSEvent.mouseLocation) && $0.isFullScreen }
            ?? previews.filter { $0.panel.frame.contains(NSEvent.mouseLocation) }
                .min { (rank[$0.panel.windowNumber] ?? Int.max) < (rank[$1.panel.windowNumber] ?? Int.max) }
            ?? previews.first { $0.panel === event.window }
        guard let target else { return false }
        if fullScreen { target.toggleFullScreen() }
        else if back { target.goBack() }
        else if forward { target.goForward() }
        else { target.copyURL() }
        return true
    }

    /// For the debug harness: what's open, front to back.
    func stackSummary() -> [String] {
        let rank = Self.screenOrder()
        return cards.filter { $0.panel.isVisible }
            .sorted { (rank[$0.panel.windowNumber] ?? Int.max) < (rank[$1.panel.windowNumber] ?? Int.max) }
            .map { $0 is WebCard ? "preview" : "card" }
    }

    func debugTopPreview() -> WebCard? { cards.last(where: { $0 is WebCard }) as? WebCard }
    /// For the debug harness: the topmost lookup card.
    func debugTopCard() -> LensCard? { cards.last(where: { $0 is LensCard }) as? LensCard }

    /// For the debug harness: opens a page preview from the topmost card, as a citation click does.
    func debugPreviewFromTopCard(_ url: URL) {
        guard let card = cards.last(where: { $0 is LensCard }) as? LensCard else { return }
        preview(url, title: url.host ?? "", from: card)
    }

    /// The visible card or preview highest in the window order.
    private func topmostVisible() -> StackCard? {
        let visible = cards.filter { $0.panel.isVisible }
        let rank = Self.screenOrder()
        return visible.min { a, b in
            (rank[a.panel.windowNumber] ?? Int.max) < (rank[b.panel.windowNumber] ?? Int.max)
        } ?? visible.last
    }

    /// Window number → position on screen, front first. (NSApp.orderedWindows puts the key panel first
    /// even when a non-key preview sits above it, so ask the window server.)
    private static func screenOrder() -> [Int: Int] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var rank: [Int: Int] = [:]
        for (i, w) in list.enumerated() {
            if let n = w[kCGWindowNumber as String] as? Int, rank[n] == nil { rank[n] = i }
        }
        return rank
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let pinchMonitor { NSEvent.removeMonitor(pinchMonitor) }
        pinchMonitor = nil
    }
}

// MARK: - Views (the card itself is in CardView.swift)

/// Fires after the pointer rests on a view for `delay` seconds. Works in our non-activating panels,
/// which don't get SwiftUI hover events while another app is active. Doesn't block clicks.
struct HoverArea: NSViewRepresentable {
    var delay: TimeInterval
    var action: () -> Void

    func makeNSView(context: Context) -> HoverView {
        let v = HoverView()
        v.delay = delay
        v.action = action
        return v
    }

    func updateNSView(_ v: HoverView, context: Context) {
        v.delay = delay
        v.action = action
    }

    final class HoverView: NSView {
        var delay: TimeInterval = 0.4
        var action: () -> Void = {}
        private var pending: DispatchWorkItem?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) {
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.action() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        override func mouseExited(with event: NSEvent) {
            pending?.cancel()
            pending = nil
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }   // let clicks reach the link
    }
}

/// Inline Markdown links ([label](url)) in a card's text.
enum MarkdownLinks {
    private static let regex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\((https?://[^)\s]+)\)"#)

    static func extract(from text: String) -> [(label: String, url: URL)] {
        let ns = text as NSString
        return (regex?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []).compactMap { m in
            guard let u = URL(string: ns.substring(with: m.range(at: 2))) else { return nil }
            return (ns.substring(with: m.range(at: 1)), u)
        }
    }
}

/// Marks where a double-click changes the card's size (`LensPanel.sendEvent` does it, as with dragging).
struct DoubleClickArea: NSViewRepresentable {
    var action: () -> Void

    func makeNSView(context: Context) -> Area { let v = Area(); v.action = action; return v }
    func updateNSView(_ v: Area, context: Context) { v.action = action }

    final class Area: NSView {
        var action: () -> Void = {}
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (window as? LensPanel)?.doubleClick = self
        }
    }
}

/// Lets the user drag the card by its header (SwiftUI content doesn't support background dragging).
struct WindowDragArea: NSViewRepresentable {
    var onDrag: () -> Void

    func makeNSView(context: Context) -> DragView {
        let v = DragView()
        v.onDrag = onDrag
        return v
    }

    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.onDrag = onDrag
    }

    final class DragView: NSView {
        var onDrag: () -> Void = {}
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (window as? LensPanel)?.dragHandle = self
        }
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }
    }
}

import AppKit
import SwiftUI

// Edit mode: select text anywhere, press the edit shortcut (⌥⇧`), pick a preset or type what to change,
// look at the change, and Return puts it in place of the selection. Reading and replacing: EditTarget.swift.

@MainActor
final class EditViewModel: ObservableObject {
    enum Phase { case choosing, working, done }

    let target: EditTarget
    let presets: [EditPreset]
    private let client: any LLMClient
    private let ends: (lead: String, core: String, trail: String)

    @Published private(set) var phase = Phase.choosing
    @Published var draft = ""
    /// Which chip Return picks; `presets.count` is Custom.
    @Published var highlighted = 0
    /// Custom was picked: number keys type numbers.
    @Published var typing = false
    /// The chip whose edit is showing.
    @Published private(set) var ran: Int?
    /// What's running or was run last ("Tighten").
    @Published private(set) var label = ""
    @Published private(set) var result = ""
    @Published private(set) var streaming = ""
    @Published private(set) var diff = TextDiff()
    @Published var showChanges = true
    @Published var message: String?
    @Published var copied = false
    /// The result is being changed by hand. Starts with a click on it or Tab.
    @Published private(set) var editing = false
    private(set) var editedByHand = false
    /// The edit only corrects mistakes.
    private var fixing = false
    /// How tall the edited text may get before it scrolls.
    var textRoom: CGFloat = 280

    private var task: Task<Void, Never>?
    private var runID = UUID()
    /// How many edits were tried in this bar.
    private(set) var runs = 0
    private var recordCancel: (() -> Void)?
    /// This edit in the interaction log (InteractionLog.swift), if that's on.
    let log: LogContext
    /// What the model wrote, before any change by hand.
    private(set) var suggested = ""

    init(target: EditTarget, client: any LLMClient, presets: [EditPreset] = EditPreset.current) {
        self.target = target
        log = LogContext()
        log.fields = ["app": target.appName, "selection": target.text, "place": "\(target.place)"]
        self.client = client
        self.presets = presets.filter(\.isUsable)
        let plain = EditPrompt.split(target.text)
        ends = (plain.lead, target.rich?.tagged ?? plain.core, plain.trail)
        if self.presets.isEmpty { typing = true }
    }

    /// With formatting, `original` and `result` carry tags: <b>91%</b>.
    var rich: RichText? { target.rich }
    var original: String { ends.core }
    var originalPlain: String { RichText.plain(ends.core) }
    var unchanged: Bool { phase == .done && result == ends.core }
    /// What goes in place of the selection.
    var replacement: String { ends.lead + (rich == nil ? result : RichText.plain(result)) + ends.trail }
    /// The same as HTML and RTF, where there's formatting to keep.
    var richReplacement: [NSPasteboard.PasteboardType: Data] {
        rich?.clipboardTypes(ends.lead + result + ends.trail) ?? [:]
    }

    private func diffed(_ text: String) -> TextDiff {
        rich == nil ? TextDiff(ends.core, text) : TextDiff(RichText.plain(ends.core), RichText.plain(text))
    }

    /// Nothing left after editing by hand: replacing would just delete the selection.
    var emptied: Bool { phase == .done && RichText.plain(result).trimmed.isEmpty }

    func startEditing() {
        guard phase == .done else { return }
        editing = true
    }

    /// Back to looking at the edit; what was typed stays.
    func stopEditing(showChanges show: Bool? = nil) {
        guard editing else { return }
        editing = false
        diff = diffed(result)
        showChanges = show ?? showChanges
    }

    func setResult(_ text: String) {
        guard editing, phase == .done, text != result else { return }
        result = text
        editedByHand = true
        message = nil
    }

    /// The chip at an index: a preset, or Custom after the last one.
    func pick(_ i: Int) {
        guard i <= presets.count else { return }
        highlighted = i
        if i == presets.count { typing = true; return }
        typing = false
        ran = i
        let p = presets[i]
        run(instruction: p.instruction, label: p.name, id: EditPreset.defaults.contains { $0.id == p.id } ? p.id : "own")
    }

    /// The arrow keys and Tab: the next chip, or the one before.
    func move(_ d: Int) {
        let n = presets.count + 1
        highlighted = (highlighted + d + n) % n
        typing = highlighted == presets.count
    }

    /// With an edit showing, another chip is highlighted: Return runs that one instead of replacing the text.
    var elsewhere: Bool { phase == .done && highlighted != ran }

    /// Return in the box: before there's a result it edits the selection, after that it changes the result further.
    func submitDraft() {
        let words = draft.trimmed
        guard !words.isEmpty, phase != .working else { return }
        draft = ""
        let refining = phase == .done
        if !refining || highlighted == presets.count { highlighted = presets.count; ran = highlighted }   // Custom
        run(instruction: words, label: words, id: refining ? "refine" : "custom", on: refining && !emptied ? result : nil)
    }

    /// An edit that isn't one of the chips (picked in the one-shortcut menu): shown as Custom, so Return replaces.
    func runOwn(instruction: String, label: String, id: String) {
        highlighted = presets.count
        ran = presets.count
        typing = false
        run(instruction: instruction, label: label, id: id)
    }

    func run(instruction: String, label: String, id: String, on text: String? = nil) {
        fixing = id == "spelling" || id == "code-fix"
        stop()
        stopEditing()
        let input = text ?? ends.core
        runs += 1
        self.label = label
        message = nil
        streaming = ""
        phase = .working
        let isRich = rich != nil
        let run = UUID(), started = Date(), model = client.model, app = target.appName
        let client = client.logged("edit", log, ["preset": id, "label": label, "instruction": instruction, "input": input])
        runID = run
        var out = "", reason = "", usage = Usage(), firstText = -1
        func record(_ outcome: String, error: Error? = nil) {
            var f: [String: Any] = ["outcome": outcome, "preset": id, "model": model, "app": app, "firstTextMs": firstText,
                                    "totalMs": Int(Date().timeIntervalSince(started) * 1000), "chars": input.count, "rich": isRich,
                                    "cost": Pricing.cost(model: model, usage: usage)]
            f.merge(usage.fields) { _, new in new }
            if let error { f["errorKind"] = ClaudeError.kind(of: error) }
            if let status = (error as? ClaudeError)?.status { f["status"] = status }
            Metrics.shared.record("edit", f)
        }
        recordCancel = { record("cancelled") }
        task = Task { [weak self] in
            do {
                try await client.stream(system: EditPrompt.system,
                                        messages: [["role": "user", "content": EditPrompt.user(instruction, input, rich: isRich)]],
                                        overrides: EditPrompt.overrides(model: model, chars: input.count)) { e in
                    guard let self, self.runID == run else { return }
                    switch e {
                    case .text(let t):
                        if firstText < 0 { firstText = Int(Date().timeIntervalSince(started) * 1000) }
                        out += t
                        self.streaming = out
                    case .usage(let u): usage = u
                    case .stopped(let r): reason = r
                    default: break
                    }
                }
                guard let self, self.runID == run else { return }
                self.recordCancel = nil
                let edited = EditPrompt.clean(out, original: input)
                // Never offer half an edit: replacing the selection with it would lose the rest.
                if reason == "max_tokens" {
                    record("max_tokens")
                    self.fail("The edit ran out of room. Try a shorter selection.")
                } else if reason == "refusal" {
                    record("refusal")
                    self.fail("The model declined to make this edit.")
                } else if reason.isEmpty {
                    record("error")
                    self.fail("The answer was cut off. Try again.")
                } else if edited.isEmpty {
                    record("empty")
                    self.fail("No answer came back. Try again.")
                } else {
                    record(edited == input ? "unchanged" : "ok")
                    self.show(edited)
                }
            } catch {
                guard let self, self.runID == run else { return }
                self.recordCancel = nil
                record("error", error: error)
                self.fail(error.localizedDescription)
            }
        }
    }

    private func show(_ text: String) {
        result = text
        suggested = text
        editedByHand = false
        diff = diffed(text)
        // Fixes show what was corrected; a rewrite reads better clean, with the changes a click away.
        showChanges = diff.ratio < (fixing ? 0.7 : 0.1)
        streaming = ""
        phase = .done
    }

    private func fail(_ why: String) {
        streaming = ""
        phase = result.isEmpty ? .choosing : .done
        message = why
    }

    /// Stops what's running. The last result, if there is one, is still there.
    func stop() {
        guard phase == .working else { return }
        recordCancel?()
        recordCancel = nil
        runID = UUID()
        task?.cancel()
        task = nil
        streaming = ""
        phase = result.isEmpty ? .choosing : .done
    }

    func copy() {
        guard phase == .done else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        for (type, data) in richReplacement { item.setData(data, forType: type) }
        item.setString(replacement, forType: .string)
        pb.writeObjects([item])
        copied = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.copied = false
        }
    }
}

// MARK: - Controller

@MainActor
final class EditController {
    private(set) var vm: EditViewModel?
    private var panel: LensPanel?
    private var pid: pid_t = 0
    private var opening = false, applying = false
    private var hangs = true   // from its top edge; else it grows up from its bottom edge
    private var keyMonitor: Any?
    private var appObserver: NSObjectProtocol?
    /// The window and tab the bar was opened in.
    private var source: SourceKey?
    private var followTimer: Timer?
    private var reading = false
    private var lastOutcome = ""
    private let openSettings: () -> Void

    init(openSettings: @escaping () -> Void) {
        self.openSettings = openSettings
        // Like cards, the bar belongs to the app, window and tab it was opened in.
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, !self.applying, pid != ProcessInfo.processInfo.processIdentifier else { return }
                if pid == self.pid { self.follow() } else { panel.orderOut(nil) }
            }
        }
    }

    /// The edit shortcut. Pressing it again closes the bar.
    func trigger() {
        guard !opening, !applying else { return }
        if panel?.isVisible == true { return close() }
        // Our own windows are off limits, except the welcome tour's practice box.
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier || Tour.practiceIsKey else { return }
        let pid = app.processIdentifier
        Task { await open(pid: pid) }
    }

    /// Shows the bar while the window and tab it was opened in are in front, and hides it while they aren't.
    /// Tabs switch without any notification, so this runs on a timer.
    private func follow() {
        guard let panel, !applying, !reading,
              let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              front != ProcessInfo.processInfo.processIdentifier else { return }
        guard front == pid else { return panel.orderOut(nil) }
        reading = true
        Task {
            let now = await Task.detached { SourceTracker.current(pid: front) }.value
            reading = false
            // Anything may have happened while that was read.
            guard self.panel === panel, !applying, NSWorkspace.shared.frontmostApplication?.processIdentifier == front else { return }
            let here = source.map { now.matches($0) } ?? true
            if here, !panel.isVisible {
                panel.makeKeyAndOrderFront(nil)
                lensLog.notice("edit: back in its tab (\(now.brief, privacy: .public))")
            } else if !here, panel.isVisible {
                panel.orderOut(nil)
                lensLog.notice("edit: hidden, another tab or window (\(now.brief, privacy: .public))")
            }
        }
    }

    /// `then`: what to do once the bar is up, such as running a preset picked in the one-shortcut menu.
    func open(pid: pid_t, menu: UUID? = nil, then: ((EditViewModel) -> Void)? = nil) async {
        guard !opening else { return }
        close()
        guard let client = AppSettings.shared.makeEditClient() else { return openSettings() }
        opening = true
        defer { opening = false }
        let mouse = NSEvent.mouseLocation
        let place = Task.detached { SourceTracker.current(pid: pid) }
        // Before any window of ours is up, so the app still has the keyboard.
        let read = await Task.detached { EditCapture.read(pid: pid) }.value
        self.pid = pid
        source = await place.value
        switch read {
        case .success(let target):
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let point = CGPoint(x: mouse.x, y: top - mouse.y)
            let rect = await Task.detached { await EditCapture.locate(target, near: point) }.value
            let vm = EditViewModel(target: target, client: client)
            Tour.note(.editOpened)
            vm.log.menu = menu
            if let w = source?.logFields { vm.log.fields.merge(w) { _, new in new } }
            // Edits don't send a picture; the log keeps one of where the text was, never with our own windows in it.
            if InteractionLog.shared.enabled, AppSettings.shared.includeScreenshot {
                let log = vm.log, spot = rect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? point
                Task { log.screenshot = await ScreenSnapshot.capture(around: spot) }
            }
            self.vm = vm
            lensLog.notice("edit: chars=\(target.text.count) how=\(Self.name(target.how), privacy: .public) place=\(String(describing: target.place), privacy: .public) reported=\(target.rect.map { "\($0)" } ?? "-", privacy: .public) exact=\(target.rectIsExact) used=\(rect.map { "\($0)" } ?? "-", privacy: .public)")
            show(AnyView(EditBar(vm: vm, onApply: { [weak self] in Task { await self?.apply() } },
                                 onCopy: { [weak self] in self?.copy() }, onClose: { [weak self] in self?.close() },
                                 onHeight: { [weak self] in self?.resize($0) })),
                 near: rect, mouse: mouse)
            then?(vm)
        case .failure(let e):
            lensLog.notice("edit: can't read (\(String(describing: e), privacy: .public))")
            InteractionLog.shared.write("edit_error", ["message": e.message, "app": NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""])
            show(AnyView(EditNote(message: e.message, onClose: { [weak self] in self?.close() },
                                  onHeight: { [weak self] in self?.resize($0) })),
                 near: nil, mouse: mouse)
        }
    }

    /// Return: replaces the selection, or copies where it can't be replaced. `force` (⌘Return) tries to replace it anyway.
    func apply(force: Bool = false) async {
        guard let vm, let panel, vm.phase == .done, !applying else { return }
        if vm.unchanged { return close() }
        if vm.emptied { vm.message = "There's no text left to put in."; return }
        if vm.target.place == .terminal || (vm.target.place == .readOnly && !force) { return copy() }
        applying = true
        panel.orderOut(nil)   // the app gets the keyboard back
        let outcome = await EditCapture.replace(vm.target, with: vm.replacement, rich: vm.richReplacement)
        applying = false
        lensLog.notice("edit: \(String(describing: outcome), privacy: .public)")
        if outcome != .replaced { InteractionLog.shared.write("edit_error", ["message": String(describing: outcome)], session: vm.log.session) }
        switch outcome {
        case .replaced:
            Tour.note(.edited)
            return end("replaced")
        case .selectionChanged:
            vm.message = "The selected text changed, so nothing was replaced. Select it again and press Return, or ⌘C to copy the edit."
        case .appGone:
            vm.message = "Couldn't get back to \(vm.target.appName). ⌘C copies the edit."
        case .notPasted:
            vm.copy()
            vm.message = "Couldn't replace the text here, so the edit is on your clipboard. Press ⌘V where you want it."
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func copy() {
        guard let vm, vm.phase == .done, !vm.emptied else { return }
        vm.copy()
        lastOutcome = "copied"
        if vm.target.place != .editable { vm.message = "Copied. This text can't be changed here." }
    }

    func close() { end(lastOutcome.isEmpty ? "cancelled" : lastOutcome) }

    private func end(_ outcome: String) {
        guard let panel else { return }
        if let vm {
            vm.stop()
            if outcome != "replaced" { let t = vm.target; Task.detached { EditCapture.restoreCaret(t) } }
            Metrics.shared.record("edit_closed", ["outcome": outcome, "app": vm.target.appName, "how": Self.name(vm.target.how), "byHand": vm.editedByHand])
            InteractionLog.shared.write("edit_closed", [
                "outcome": outcome, "label": vm.label, "runs": vm.runs, "byHand": vm.editedByHand, "unchanged": vm.unchanged,
                "suggested": vm.suggested, "final": vm.phase == .done ? vm.result : "",
            ], session: vm.log.session)
        }
        panel.orderOut(nil)
        self.panel = nil
        followTimer?.invalidate()
        followTimer = nil
        source = nil
        vm = nil
        lastOutcome = ""
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: Window

    private func show(_ view: AnyView, near rect: CGRect?, mouse: NSPoint) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        // Not found? The pointer is usually at one end of what was just selected.
        let anchor = rect.map { NSRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) }
            ?? NSRect(x: mouse.x, y: mouse.y - 16, width: 1, height: 32)
        let size = NSSize(width: EditBar.width, height: 150)
        let p = makeCardPanel(size: size, glass: true)
        p.styleMask.remove(.resizable)
        p.minSize = NSSize(width: 100, height: 40)
        p.ownsKeys = true
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        p.contentView = host
        let vf = screen(for: anchor)
        let spot = EditPlace.spot(for: anchor, in: vf, width: size.width, chars: vm?.originalPlain.count ?? 0)
        vm?.textRoom = spot.textRoom
        hangs = spot.side != .above
        let origin = NSPoint(x: spot.x, y: hangs ? spot.edge - size.height : spot.edge)
        p.setFrame(NSRect(origin: clamp(origin, size, vf), size: size), display: true)
        panel = p
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.key(e) ?? false } ? nil : e
        }
        p.makeKeyAndOrderFront(nil)
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(t, forMode: .common)
        followTimer = t
    }

    /// Grows and shrinks away from the selection.
    private func resize(_ height: CGFloat) {
        guard let panel, height > 20, abs(panel.frame.height - height) > 0.5 else { return }
        let f = panel.frame, size = NSSize(width: f.width, height: height)
        let origin = NSPoint(x: f.minX, y: hangs ? f.maxY - height : f.minY)
        panel.setFrame(NSRect(origin: clamp(origin, size, screen(for: f)), size: size), display: true)
        DispatchQueue.main.async { panel.invalidateShadow() }
    }

    private func area(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }

    private func screen(for r: NSRect) -> NSRect {
        (NSScreen.screens.max { a, b in area(a.frame, r) < area(b.frame, r) } ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func clamp(_ o: NSPoint, _ s: NSSize, _ vf: NSRect) -> NSPoint {
        NSPoint(x: max(vf.minX, min(o.x, vf.maxX - s.width)), y: max(vf.minY, min(o.y, vf.maxY - s.height)))
    }

    // MARK: Keys

    private func key(_ e: NSEvent) -> Bool {
        guard let panel, e.window === panel else { return false }
        let field = panel.firstResponder as? NSTextView
        if field?.hasMarkedText() == true { return false }   // still composing a character
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        guard let vm else {   // just a message
            if [53, 36, 76].contains(e.keyCode) { close(); return true }
            return false
        }
        // Changing the result by hand: the keys type, but ⌘Return applies, and Tab and Esc go back.
        if vm.editing, let field, !field.isFieldEditor {
            switch e.keyCode {
            case 53: vm.stopEditing()
            case 48 where mods.isEmpty: vm.stopEditing(showChanges: true)
            case 36 where mods == .command, 76 where mods == .command: Task { await apply() }
            case 11 where mods == .command && vm.rich != nil, 34 where mods == .command && vm.rich != nil,
                 32 where mods == .command && vm.rich != nil:   // ⌘B ⌘I ⌘U
                RichEditor.toggle(e.keyCode == 11 ? .bold : e.keyCode == 34 ? .italic : .underline, in: field)
            default:
                guard mods == .command, e.charactersIgnoringModifiers == "c", field.selectedRange().length == 0 else { return false }
                copy()
            }
            return true
        }
        let blank = vm.draft.trimmed.isEmpty
        switch e.keyCode {
        case 53:   // Esc
            if vm.phase == .working { vm.stop() } else { close() }
        case 36, 76:   // Return
            if mods == .command { Task { await apply(force: true) }; return true }
            guard mods.isEmpty else { return false }
            if !blank { vm.submitDraft() }
            else if vm.phase == .choosing || vm.elsewhere { vm.pick(vm.highlighted) }
            else { Task { await apply() } }
        case 48 where mods.isEmpty:   // Tab
            if vm.phase == .done {
                vm.startEditing()
            } else if vm.phase == .choosing {
                vm.move(e.modifierFlags.contains(.shift) ? -1 : 1)
            }
        case 123, 124:   // ← →, unless they're moving through what's typed
            guard vm.draft.isEmpty, mods.isEmpty, !e.modifierFlags.contains(.shift), vm.phase != .working else { return false }
            vm.move(e.keyCode == 124 ? 1 : -1)
        default:
            let c = e.charactersIgnoringModifiers ?? ""
            if mods == .command, c == "c", vm.phase == .done, (field?.selectedRange().length ?? 0) == 0 {
                copy()
                return true
            }
            if mods.isEmpty, vm.draft.isEmpty, !vm.typing, let n = Int(c), n >= 1, n <= vm.presets.count + 1 {
                vm.pick(n - 1)
                return true
            }
            return false
        }
        return true
    }

    private static func name(_ how: EditTarget.How) -> String {
        switch how {
        case .accessibility: "ax"
        case .copy: "copy"
        case .paragraph: "paragraph"
        }
    }

    var debugState: [String: Any] {
        guard let vm else { return ["open": panel != nil] }
        let f = panel?.frame ?? .zero
        return ["open": true, "visible": panel?.isVisible ?? false, "key": panel?.isKeyWindow ?? false,
                "source": source?.description ?? "-",
                "text": vm.target.text, "how": Self.name(vm.target.how), "place": "\(vm.target.place)",
                "rect": vm.target.rect.map { "\($0)" } ?? "-", "phase": "\(vm.phase)", "result": vm.result, "rich": vm.rich?.tagged ?? NSNull(),
                "message": vm.message ?? NSNull(), "frame": [f.minX, (NSScreen.screens.first?.frame.maxY ?? 0) - f.maxY, f.width, f.height]]
    }
}

// MARK: - Views

struct EditBar: View {
    static let width: CGFloat = 480
    static let accent = EntityKind.generic.color

    @ObservedObject var vm: EditViewModel
    var onApply: () -> Void = {}
    var onCopy: () -> Void = {}
    var onClose: () -> Void = {}
    var onHeight: (CGFloat) -> Void = { _ in }
    private enum Field { case box, text }
    @FocusState private var focused: Field?
    @State private var textHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            chips
            if vm.phase != .choosing { preview }
            if let m = vm.message { note(m) }
            field
            if vm.phase == .done { actions }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .modifier(EditGlass(onHeight: onHeight))
        .task {
            try? await Task.sleep(for: .milliseconds(50))   // once the panel is on screen
            focused = .box
        }
        .onChange(of: vm.phase) { focused = .box }
        .onChange(of: vm.editing) { _, on in
            Task { focused = on ? .text : .box }   // once the editor is there
        }
        .onChange(of: focused) { _, f in if f == .box { vm.stopEditing() } }
        .onChange(of: vm.typing) { focused = .box }
    }

    private var header: some View {
        EditHeader(title: "“" + vm.originalPlain.prefix(80).replacingOccurrences(of: "\n", with: " ") + "”", onClose: onClose)
    }

    private var chips: some View {
        FlowLayout(spacing: 6) {
            ForEach(Array(vm.presets.enumerated()), id: \.element.id) { i, p in chip(i, p.name, p.instruction) }
            chip(vm.presets.count, EditPreset.ownName, "Type what to change")
        }
    }

    private func chip(_ i: Int, _ name: String, _ help: String) -> some View {
        let on = vm.highlighted == i
        return Button { vm.pick(i); focused = .box } label: {
            HStack(spacing: 6) {
                Text("\(i + 1)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .frame(minWidth: 15, minHeight: 15)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(on ? Color.white.opacity(0.25) : Color.primary.opacity(0.08)))
                Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(on ? Color.white : Color.primary.opacity(0.8))
            .padding(.leading, 5).padding(.trailing, 10).padding(.vertical, 4.5)
            .background(Capsule().fill(on ? AnyShapeStyle(Self.accent.gradient) : AnyShapeStyle(Color.primary.opacity(0.06))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var preview: some View {
        if vm.phase == .working, vm.streaming.trimmed.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("\(vm.label)…").font(.system(size: 12.5)).lineLimit(1)
                Spacer()
                Text("esc to stop").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
        } else if vm.editing {
            editor
        } else if vm.unchanged {
            Label("Nothing to change", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
                .padding(.vertical, 4)
        } else {
            ScrollView {
                text
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(GeometryReader { g in
                        Color.clear.onAppear { textHeight = g.size.height }.onChange(of: g.size.height) { _, h in textHeight = h }
                    })
                    .contentShape(Rectangle())
                    .onTapGesture { vm.startEditing() }
            }
            .frame(height: min(textHeight, vm.textRoom))
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
            .help(vm.phase == .done ? "Click to edit (Tab)" : "")
        }
    }

    /// The result, to change by hand.
    @ViewBuilder private var editorField: some View {
        if vm.rich != nil {
            RichEditor(tagged: vm.result, onChange: { vm.setResult($0) })
                .focused($focused, equals: .text)
                .padding(.horizontal, 5).padding(.vertical, 10)
        } else {
            TextEditor(text: Binding(get: { vm.result }, set: { vm.setResult($0) }))
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .focused($focused, equals: .text)
                .padding(.horizontal, 5).padding(.vertical, 10)
        }
    }

    private var editor: some View {
        editorField
            .frame(height: min(max(textHeight, 42), vm.textRoom))
            .background(alignment: .top) {   // the same text, to know how tall it is
                Text(RichText.display(vm.result + " "))
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { g in
                        Color.clear.onAppear { textHeight = g.size.height }.onChange(of: g.size.height) { _, h in textHeight = h }
                    })
                    .hidden()
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Self.accent.opacity(0.5)))
            .accessibilityLabel("Edited text")
    }

    private var text: Text {
        if vm.phase == .working { return Text(vm.rich != nil ? RichText.plain(vm.streaming) : vm.streaming).foregroundColor(.secondary) }
        if vm.showChanges { return Text(Self.marked(vm.diff, styled: vm.rich != nil ? RichText.display(vm.result) : nil)) }
        return vm.rich != nil ? Text(RichText.display(vm.result)) : Text(vm.result)
    }

    /// `styled`: the result with its bold and italic, which the words it keeps and adds show in.
    static func marked(_ diff: TextDiff, styled: AttributedString? = nil) -> AttributedString {
        var out = AttributedString()
        var at = styled?.startIndex
        for (i, p) in diff.pieces.enumerated() {
            // A gap between a word and the one that replaces it, unless there's one already.
            if p.kind == .added, i > 0, diff.pieces[i - 1].kind == .removed,
               diff.pieces[i - 1].text.last?.isWhitespace != true, p.text.first?.isWhitespace != true { out += AttributedString(" ") }
            var a = AttributedString(p.text)
            if p.kind != .removed, let styled, let start = at {
                let end = styled.characters.index(start, offsetBy: p.text.count, limitedBy: styled.endIndex) ?? styled.endIndex
                if styled.characters[start..<end].count == p.text.count, String(styled.characters[start..<end]) == p.text {
                    a = AttributedString(styled[start..<end])
                }
                at = end
            }
            switch p.kind {
            case .same: break
            case .removed:
                a.foregroundColor = .red
                a.strikethroughStyle = .single
            case .added:
                a.foregroundColor = .green
                a.backgroundColor = .green.opacity(0.16)
                a.font = .system(size: 13.5, weight: .semibold)
            }
            out += a
        }
        return out
    }

    private func note(_ m: String) -> some View {
        Label(m, systemImage: "info.circle")
            .font(.system(size: 11.5))
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil.line").font(.system(size: 11, weight: .semibold)).foregroundStyle(Self.accent)
            TextField("", text: $vm.draft, prompt: Text(prompt).foregroundColor(.secondary))
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($focused, equals: .box)
            if !vm.draft.isEmpty {
                Image(systemName: "return").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(vm.typing ? Self.accent.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: vm.typing ? 1 : 0.5))
    }

    private var prompt: String {
        if vm.elsewhere, vm.presets.indices.contains(vm.highlighted) { return "Return: \(vm.presets[vm.highlighted].name)" }
        if vm.phase == .done { return "Change it more, like “friendlier”" }
        return vm.typing ? "What should change?" : "Or type what to change, like “make it formal”"
    }

    private var actions: some View {
        // While the text is being edited, Return starts a new line.
        let key = vm.editing ? "⌘↩" : vm.elsewhere ? "" : "↩", primary = vm.editing || !vm.elsewhere
        return HStack(spacing: 8) {
            if vm.unchanged {
                action("Done", key, primary: primary, onClose)
            } else if vm.target.place == .editable {
                action("Replace", key, primary: primary, onApply)
                action(vm.copied ? "Copied" : "Copy", "⌘C", onCopy)
            } else {
                action(vm.copied ? "Copied" : "Copy", key, primary: primary, onCopy)
            }
            Spacer()
            if vm.editing {
                action("Show changes", "⇥") { vm.stopEditing(showChanges: true) }
            } else {
                if !vm.unchanged { action(vm.showChanges ? "Hide changes" : "Show changes", "") { vm.showChanges.toggle() } }
                action("Edit text", "⇥") { vm.startEditing() }
            }
        }
    }

    private func action(_ title: String, _ key: String, primary: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .semibold))
                if !key.isEmpty { Text(key).font(.system(size: 10.5, weight: .medium, design: .rounded)).opacity(0.65) }
            }
            .foregroundStyle(primary ? Color.white : Color.primary.opacity(0.8))
            .padding(.horizontal, 12).padding(.vertical, 5.5)
            .background(Capsule().fill(primary ? AnyShapeStyle(Self.accent.gradient) : AnyShapeStyle(Color.primary.opacity(0.06))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct EditHeader: View {
    let title: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil.line")
                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(EditBar.accent.gradient))
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 6)
            HeaderButton(symbol: "gearshape", help: "Settings", action: OpenSettings.now)
            HeaderButton(symbol: "xmark", help: "Cancel (Esc)", action: onClose)
        }
        .padding(.top, 10)
        .background(WindowDragArea(onDrag: {}))
    }
}

/// Why there's nothing to edit.
private struct EditNote: View {
    let message: String
    let onClose: () -> Void
    let onHeight: (CGFloat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EditHeader(title: "Edit", onClose: onClose)
            Text(message).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
        .modifier(EditGlass(onHeight: onHeight))
    }
}

/// The bar's body, in the cards' style. Reports its height so the window can follow.
private struct EditGlass: ViewModifier {
    let onHeight: (CGFloat) -> Void
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: LensView.radius, style: .continuous)
        content
            .frame(width: EditBar.width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GlassBackground()
                RadialGradient(colors: [EditBar.accent.opacity(scheme == .dark ? 0.26 : 0.12), .clear], center: .topLeading, startRadius: 0, endRadius: 300)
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
    }
}

/// Left to right, wrapping.
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = rows(subviews, proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? r.width, height: r.height)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, rows(subviews, b.width).points) {
            v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: ProposedViewSize(width: min(b.width, v.sizeThatFits(.unspecified).width), height: nil))
        }
    }

    private func rows(_ views: Subviews, _ width: CGFloat) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0, points: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            widest = max(widest, x - spacing)
            row = max(row, s.height)
        }
        return (points, widest, y + row)
    }
}

// MARK: - Settings

/// Settings › General › Edit actions.
struct EditingPane: View {
    @State private var presets = EditPreset.current

    var body: some View {
        Form {
            Section {
                ForEach(presets.indices, id: \.self) { i in
                    PresetRow(preset: binding(i), number: i + 1, isFirst: i == 0, isLast: i == presets.count - 1,
                              move: { d in presets.swapAt(i, i + d) }, remove: { presets.remove(at: i) })
                }
                HStack {
                    Button("Add an action", systemImage: "plus") { presets.append(EditPreset(name: "", instruction: "")) }
                        .disabled(presets.count >= EditPreset.limit)
                    Spacer()
                    if presets != EditPreset.defaults { Button("Restore the originals") { presets = EditPreset.defaults } }
                }
                Text("The number is the key that picks it. “\(EditPreset.ownName)”, where you type what to change, always comes last.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: presets) { _, p in EditPreset.save(p) }
    }

    /// Safe while a row is being removed.
    private func binding(_ i: Int) -> Binding<EditPreset> {
        Binding(get: { presets.indices.contains(i) ? presets[i] : EditPreset(id: "", name: "", instruction: "") },
                set: { if presets.indices.contains(i) { presets[i] = $0 } })
    }
}

private struct PresetRow: View {
    @Binding var preset: EditPreset
    let number: Int, isFirst: Bool, isLast: Bool
    let move: (Int) -> Void
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
            VStack(alignment: .leading, spacing: 4) {
                TextField("Name", text: $preset.name, prompt: Text("Name, such as Make it formal")).font(.body.weight(.medium))
                TextField("Instruction", text: $preset.instruction, prompt: Text("What to do to the text"), axis: .vertical)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1...5)
            }
            .labelsHidden()
            .textFieldStyle(.plain)
            HStack(spacing: 2) {
                Button("Move up", systemImage: "chevron.up") { move(-1) }.disabled(isFirst)
                Button("Move down", systemImage: "chevron.down") { move(1) }.disabled(isLast)
                Button("Remove", systemImage: "trash", action: remove)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }
}

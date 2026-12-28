import AppKit
import ApplicationServices
import SwiftUI

// The welcome tour: a window that opens on first launch (and from the menu bar's "Welcome tour…").
// Plain text steps: welcome with the one shortcut, permissions, then one page
// each to try explain and ask, fixing text, and Save to Notes, and a cheat sheet. The free model starts downloading from the first page; the
// model page shows only for a cloud model, or when the footer's progress is clicked. Hold-to-highlight is left out on purpose.

/// What the rest of the app tells the tour, so a practice step can tick itself off.
enum TourEvent: String {
    case card, ask, voice, preview, editOpened, edited, noted
}

@MainActor
enum Tour {
    static func note(_ e: TourEvent) {
        NotificationCenter.default.post(name: .tourEvent, object: e.rawValue)
    }

    /// The tour has been seen (finished or closed). New installs see it once.
    static var done: Bool {
        get { UserDefaults.standard.bool(forKey: "tourDone") }
        set { UserDefaults.standard.set(newValue, forKey: "tourDone") }
    }

    /// The edit shortcut works in the tour's practice box, though it's one of our own windows.
    static var practiceIsKey: Bool {
        guard let w = NSApp.keyWindow, w === TourWindow.shared.window else { return false }
        return w.firstResponder is PracticeTextView
    }

    /// Before anything reads the settings: new installs start with hold-to-highlight off, and existing
    /// users (already set up, from before the tour existed) skip the tour and keep what they had.
    static func prepareDefaults() {
        let d = UserDefaults.standard
        guard d.object(forKey: "tourDone") == nil else { return }
        func keep(_ key: String, _ value: Any) { if d.object(forKey: key) == nil { d.set(value, forKey: key) } }
        if AppSettings.shared.isReady {
            done = true
            keep("holdToHighlight", true)
            // They learned ⌥` (the default then): it stays, though new installs start on ⌘1.
            if let old = try? JSONEncoder().encode(Shortcut.classic) { keep("shortcut", old) }
        } else {
            keep("holdToHighlight", false)
            // New users learn one shortcut, which opens the actions menu. The separate ask and edit
            // shortcuts are in Settings for anyone who wants them.
            keep("smartEntry", true)
            keep("askEnabled", false)
            keep("editEnabled", false)
        }
    }

    /// The shortcut opens the actions menu (the default), so the tour teaches the menu.
    static var menuOn: Bool { SmartSettings.enabled }

    /// The pointer is over the tour, which is in front: the shortcut works on its practice text, though it's our own window.
    static func onPractice(_ mouse: NSPoint) -> Bool {
        guard let w = TourWindow.shared.window, w.isVisible, NSApp.isActive, w.frame.contains(mouse) else { return false }
        return NSApp.keyWindow === w || NSApp.mainWindow === w
    }
}

extension Notification.Name {
    static let tourEvent = Notification.Name("ContextLens.tourEvent")   // object: TourEvent raw value
}

@MainActor
final class TourWindow: NSObject, NSWindowDelegate {
    static let shared = TourWindow()
    private(set) var window: NSWindow?
    var onClose: (() -> Void)?

    func show(at step: TourStep = .welcome) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: TourView(close: { [weak self] in self?.window?.close() }, step: step)))
            w.title = "Welcome to Ahamingo"
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: TourView.size.width, height: TourView.size.height))
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        Tour.done = true
        window = nil
        onClose?()
    }
}

// MARK: - Steps

enum TourStep: Int, CaseIterable {
    case welcome, model, permissions, explain, edit, notes, finish

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .model: "Your model"
        case .permissions: "Permissions"
        case .explain: "Explain and ask"
        case .edit: "Fix in place"
        case .notes: "Save to Notes"
        case .finish: "All set"
        }
    }

    /// The steps shown, in order. The model page only when it's asked for.
    static func flow(showModel: Bool) -> [TourStep] {
        let tries: [TourStep] = [.explain, .edit, .notes, .finish]
        return (showModel ? [.welcome, .model, .permissions] : [.welcome, .permissions]) + tries
    }
}

@MainActor
final class TourModel: ObservableObject {
    @Published var step: TourStep = .welcome
    @Published var seen: Set<TourEvent> = []
    /// "Use a cloud model instead" was picked on the first screen.
    @Published var cloud = false
    /// The model page is in the flow: a cloud model was picked, or the setup's progress was clicked.
    @Published var showModel = false
    private var observer: Any?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .tourEvent, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.object as? String, let e = TourEvent(rawValue: raw) else { return }
            MainActor.assumeIsolated { _ = self?.seen.insert(e) }
        }
    }

    var flow: [TourStep] { TourStep.flow(showModel: showModel || step == .model) }
    func next() { if let i = flow.firstIndex(of: step), i + 1 < flow.count { step = flow[i + 1] } }
    func back() { if let i = flow.firstIndex(of: step), i > 0 { step = flow[i - 1] } }
    func openModel() { showModel = true; step = .model }
}

struct TourView: View {
    static let size = CGSize(width: 780, height: 640)
    var close: () -> Void
    @StateObject private var model: TourModel

    init(close: @escaping () -> Void, step: TourStep = .welcome) {
        self.close = close
        let m = TourModel()
        m.step = step
        _model = StateObject(wrappedValue: m)
    }
    @State private var aiReady = AppSettings.shared.isReady
    @ObservedObject private var setup = FreeSetup.shared
    @State private var axTrusted = AXIsProcessTrusted()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            StepDots(step: model.step, flow: model.flow)
                .padding(.top, 34)
                .padding(.bottom, 14)
            Group {
                switch model.step {
                case .welcome: WelcomeStep()
                case .model: ModelStep(cloud: $model.cloud)
                case .permissions: PermissionsStep()
                case .explain: ExplainStep(seen: model.seen, ready: aiReady && axTrusted)
                case .edit: EditStep(seen: model.seen, ready: aiReady && axTrusted)
                case .notes: NotesStep(seen: model.seen, ready: axTrusted)
                case .finish: FinishStep()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 44)
            Divider()
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onReceive(timer) { _ in
            axTrusted = AXIsProcessTrusted()
            aiReady = AppSettings.shared.isReady
        }
    }

    private var footer: some View {
        HStack {
            if model.step != .welcome {
                Button("Back", action: model.back)
            }
            if let p = setup.overall, model.step != .model {
                // The setup keeps going on every step; a click shows how it's doing.
                Button(action: model.openModel) {
                    HStack(spacing: 6) {
                        ProgressView(value: p).frame(width: 90)
                        Text("Setting up the model… \(Int(p * 100))%").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("See how the setup is going")
                .padding(.leading, 8)
            }
            Spacer()
            if let hint = waitingHint {
                Text(hint).font(.callout).foregroundStyle(.secondary)
            }
            if model.step == .welcome && !setup.isRunning && !setup.isDone && !aiReady {
                Button("Use a cloud model instead") { model.cloud = true; model.openModel() }
                    .buttonStyle(.link)
                Button("Set up the free model") { setup.start(); model.next() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            } else if model.step == .finish {
                Button("Start using Ahamingo", action: close).keyboardShortcut(.defaultAction)
            } else {
                Button(nextLabel, action: model.next).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var nextLabel: String {
        switch model.step {
        case .welcome: return "Get started"
        case .model: return aiReady || setup.isRunning ? "Continue" : "Skip for now"
        case .permissions: return axTrusted ? "Continue" : "Skip for now"
        case .explain: return model.seen.isDisjoint(with: [.card, .ask, .voice]) ? "Skip" : "Continue"
        case .edit: return model.seen.contains(.edited) ? "Continue" : "Skip"
        case .notes: return model.seen.contains(.noted) ? "Continue" : "Skip"
        case .finish: return ""
        }
    }

    /// Why a practice page can't work yet. Saving to Notes needs no model.
    private var waitingHint: String? {
        guard [.explain, .edit, .notes].contains(model.step) else { return nil }
        if !axTrusted { return "Needs Accessibility (the Permissions step)" }
        if !aiReady && model.step != .notes { return setup.isRunning ? "Works once your model is ready" : "Needs a model set up" }
        return nil
    }
}

private struct StepDots: View {
    var step: TourStep
    var flow: [TourStep]
    var body: some View {
        let at = flow.firstIndex(of: step) ?? 0
        HStack(spacing: 6) {
            ForEach(Array(flow.enumerated()), id: \.element) { i, s in
                Capsule()
                    .fill(s == step ? Color.accentColor : i < at ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.12))
                    .frame(width: s == step ? 22 : 7, height: 7)
            }
        }
        .animation(.spring(duration: 0.3), value: step)
    }
}

/// Title and one or two lines under it, the same on every step.
private struct StepHeader: View {
    var title: String
    var detail: String
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 26, weight: .semibold))
            Text(LocalizedStringKey(detail)).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 560)
        .padding(.bottom, 18)
    }
}

/// A keyboard shortcut drawn as key caps.
struct KeyCaps: View {
    var keys: [String]
    /// A shortcut label such as ⌥⇧`, one cap per character.
    init(label: String) { keys = label.map(String.init) }
    init(keys: [String]) { self.keys = keys }
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                Text(k)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 20, minHeight: 20)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.15)))
            }
        }
    }
}

/// A line to do on a practice step, ticked once the app reports it.
private struct Task_: View {
    var done: Bool
    var text: Text
    /// A tip to read, not something to do: no check circle.
    var tip = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: tip ? "lightbulb" : done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(tip ? Color.orange.opacity(0.8) : done ? Color.green : Color.secondary)
                .font(.system(size: 15))
            text.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .animation(.easeOut(duration: 0.2), value: done)
    }
}

// MARK: 1. Welcome, with the shortcut

private struct WelcomeStep: View {
    var body: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(nsImage: FlamingoArt.iconImage).resizable().frame(width: 52, height: 52)
                    Text("Ahamingo").font(.system(size: 32, weight: .bold))
                }
                Text("Built to make you productive across any app by minimizing context switches and clicks. When invoked, I suggest actions based on context.")
                    .font(.title3)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 7) {
                    Label("Edit: Select text, hit the hotkey and refine it in place.", systemImage: "pencil.line")
                    Label("Quick explainers with in-place citation browsing so you don't get lost in a sea of tabs.", systemImage: "text.magnifyingglass")
                    Label("Actions: Currently supporting save to Notes. More to come.", systemImage: "note.text")
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                // One shortcut does it all; the separate ask and edit shortcuts are left to Settings.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your shortcut").font(.headline)
                    ShortcutRecorder()
                    Text("Press it anywhere and pick what to do. Click it to change.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                .padding(.top, 2)
                Text("**Free and private**: the model runs on your Mac. Setting it up downloads a model picked for this Mac (about \(ModelChoice.format(ModelChoice.likely.bytes))). It can take 10 to 30 minutes, and you can carry on meanwhile.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 360)
            SampleCard()
                .frame(width: 300, height: 375)
        }
        .padding(.top, 6)
    }
}

/// The same card the app draws, with sample content.
struct SampleCard: View {
    @StateObject private var vm: LensViewModel = {
        let vm = LensViewModel()
        vm.contextSummary = "Safari · “Aztec Empire”"
        vm.turns = [Turn(markdown: """
            # Aztec Empire
            _Place · Empire in central Mexico, 1428 to 1521_
            An alliance of three city-states, led by Tenochtitlan, that ruled much of central Mexico until Spanish forces and their allies took it.
            - **Founded:** 1428, as the Triple Alliance of Tenochtitlan, Texcoco and Tlacopan
            - **Capital:** Tenochtitlan, where Mexico City stands today
            - **Fell:** 1521
            **In this context:** Why it's younger than Oxford: teaching at Oxford began around 1096.
            """)]
        return vm
    }()

    var body: some View {
        LensView(vm: vm, onClose: {})
            .frame(width: 400, height: 500)
            .modifier(CardChrome())
            .scaleEffect(0.75)
            .frame(width: 300, height: 375)
            .allowsHitTesting(false)
    }
}

// MARK: 2. Permissions

private struct PermissionsStep: View {
    @State private var ax = AXIsProcessTrusted()
    @State private var screen = CGPreflightScreenCaptureAccess()
    @State private var mic = MicCapture.status == .authorized
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: "Let Ahamingo read the screen only when invoked",
                       detail: "macOS asks you to allow each of these in System Settings. Only the first one is needed. What Ahamingo **reads stays on this Mac** unless you choose a cloud model or send feedback.")
            VStack(spacing: 10) {
                row("Accessibility", "Reads the text under your pointer. Required.", icon: "hand.point.up.left", ok: ax) {
                    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                    open("Privacy_Accessibility")
                }
                row("Screen Recording", "Looks at a small area around the pointer, for PDFs, images and apps that hide their text. Optional.", icon: "rectangle.dashed", ok: screen) {
                    if !ScreenSnapshot.requestPermission() { open("Privacy_ScreenCapture") }
                }
                row("Microphone", "Lets you ask a card a question out loud. Speech is turned into text on this Mac. Optional.", icon: "mic", ok: mic) {
                    if MicCapture.status == .notDetermined { Task { _ = await VoicePermissions.request() } } else { open("Privacy_Microphone") }
                }
            }
            .frame(maxWidth: 580)
            Text("After you switch Accessibility on, come back here; the check turns green by itself. Screen Recording may ask you to reopen Ahamingo.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 520).padding(.top, 14)
        }
        .onReceive(timer) { _ in
            ax = AXIsProcessTrusted()
            screen = CGPreflightScreenCaptureAccess()
            mic = MicCapture.status == .authorized
        }
    }

    private func row(_ title: String, _ detail: String, icon: String, ok: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 18)).frame(width: 28).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if ok {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
            } else {
                Button("Allow…", action: action)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    private func open(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: The model (only when asked for)

/// How the free setup is going, and the way to a cloud model instead.
private struct ModelStep: View {
    @ObservedObject private var setup = FreeSetup.shared
    @AppStorage("provider") private var provider = AIProvider.claude.rawValue
    @Binding var cloud: Bool

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: cloud ? "Use a cloud model" : setup.isDone ? "Your model is ready" : "Setting up your free model",
                       detail: cloud ? "Answers come from Claude with your own API key. What you look up is sent to Claude."
                                     : "The model runs on your Mac. Your screen never leaves it, unless you send feedback. Web searches and page previews do go out to the sites they open.")
            if cloud {
                ClaudeSetup().frame(maxWidth: 620)
                Button("Use the free model on this Mac instead") { cloud = false; setup.start() }
                    .buttonStyle(.link).padding(.top, 10)
            } else {
                SetupProgress().frame(maxWidth: 620)
                if !setup.isRunning && !setup.isDone {
                    Button("Set up the free model") { setup.start() }
                        .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 14)
                }
                HStack(spacing: 18) {
                    Button("Choose another model") {
                        OpenSettings.now()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            NotificationCenter.default.post(name: .showSettingsSection, object: SettingsSection.models)
                        }
                    }
                    Button("Use a cloud model instead") { cloud = true }
                }
                .buttonStyle(.link).padding(.top, 12)
            }
        }
        .onAppear { if provider == AIProvider.claude.rawValue && AppSettings.shared.apiKey?.isEmpty == false { cloud = true } }
    }
}

/// The three parts of the free setup, each with its own line.
struct SetupProgress: View {
    @ObservedObject private var setup = FreeSetup.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // One line: what runs the model (Ollama) is part of getting the model.
            row("brain", modelTitle, oneLine)
            // Search installs quietly alongside.
            Text("Answers are checked with an open source search engine, set up along with the model.")
                .font(.caption).foregroundStyle(.secondary)
            if setup.isRunning && !setup.isDone {
                Text("You can keep going while this downloads, or close this window: it carries on, and the menu bar shows how far it is.")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    private var oneLine: FreeSetup.Part {
        switch setup.engine.state {
        case .done: return setup.model
        case .waiting where setup.model.state == .waiting: return setup.model
        default: return setup.engine
        }
    }

    private var modelTitle: String {
        let name = setup.plan?.name ?? ModelChoice.likely.name
        let size = setup.plan.map { ModelChoice.format($0.bytes) } ?? "about \(ModelChoice.format(ModelChoice.likely.bytes))"
        return "Model: \(name) (\(size), picked for this Mac)"
    }

    private func row(_ icon: String, _ title: String, _ part: FreeSetup.Part, optional: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                switch part.state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: optional ? "info.circle" : "exclamationmark.triangle.fill").foregroundStyle(.orange)
                case .working: ProgressView().controlSize(.small)
                case .waiting: Image(systemName: icon).foregroundStyle(.secondary)
                }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if let p = part.progress, part.state == .working { ProgressView(value: p) }
                if !part.detail.isEmpty { Text(part.detail).font(.callout).foregroundStyle(.secondary) }
                if case .failed(let why) = part.state {
                    Text(why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !optional { Button("Try again") { FreeSetup.shared.start() }.controlSize(.small) }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ClaudeSetup: View {
    @AppStorage("provider") private var provider = AIProvider.claude.rawValue
    @State private var key = AppSettings.shared.apiKey ?? ""
    @State private var saved = AppSettings.shared.apiKey?.isEmpty == false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SecureField("API key", text: $key, prompt: Text("sk-ant-…")).onSubmit(save)
                Button("Paste") {
                    if let s = NSPasteboard.general.string(forType: .string)?.trimmed, !s.isEmpty { key = s; save() }
                }
                Button("Save", action: save).disabled(key.trimmed.isEmpty)
            }
            HStack {
                if saved && provider == AIProvider.claude.rawValue {
                    Label("Ready: answers come from Claude Haiku 5.5.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Text("Stored on this Mac in a file only your account can read.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Link("Get a key…", destination: URL(string: "https://platform.claude.com/settings/keys")!).font(.callout)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    private func save() {
        let k = key.trimmed
        guard !k.isEmpty else { return }
        do { try AppSettings.shared.saveKey(k) } catch { problem = error.localizedDescription; return }
        problem = nil
        provider = AIProvider.claude.rawValue
        saved = true
    }
}

// MARK: 3–5. Try it

/// The practice text: a real text view, so Ahamingo reads it the way it reads any other app.
final class PracticeTextView: NSTextView {}

struct PracticeText: NSViewRepresentable {
    var text: String
    var links: [String: URL] = [:]
    var bold: [String] = []
    var size: CGFloat = 16
    var editable = false

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        let tv = PracticeTextView()
        tv.isEditable = editable
        tv.isSelectable = true
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 14, height: 12)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        tv.textStorage?.setAttributedString(attributed)
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}

    private var attributed: NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = size < 16 ? 3 : 5
        let s = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: para,
        ])
        for b in bold {
            let r = (text as NSString).range(of: b)
            if r.location != NSNotFound { s.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: size), range: r) }
        }
        for (label, url) in links {
            let r = (text as NSString).range(of: label)
            if r.location != NSNotFound { s.addAttribute(.link, value: url, range: r) }
        }
        return s
    }
}

private struct PracticeBox: View {
    var text: String
    var links: [String: URL] = [:]
    var bold: [String] = []
    var size: CGFloat = 16
    var editable = false
    var height: CGFloat = 120
    var body: some View {
        PracticeText(text: text, links: links, bold: bold, size: size, editable: editable)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 10).fill(editable ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(editable ? 0.18 : 0.08)))
    }
}

private enum Practice {
    // Dates checked (teaching at Oxford from about 1096, the Aztec
    // Triple Alliance in 1428, Māori settlement of New Zealand around 1250 to 1300).
    static let title = "Oxford University is older than the Aztec Empire."
    static let article = """
        \(title)
        Most people picture the Aztecs as a vastly ancient civilization compared to modern European institutions, yet the timelines actually overlap in reverse:
        • Oxford University: Teaching began at Oxford around 1096, and it grew rapidly into a formal university by 1167.
        • The Aztec Empire: The Mexica people didn't even arrive in the Valley of Mexico until the mid-1200s, and the Aztec Empire wasn't officially founded until 1428, more than 300 years after students were already studying at Oxford.
        Another fun bonus from the same timeline: Oxford had already been teaching students for roughly 200 years before the Māori people discovered and settled New Zealand.
        """
    static let bold = [title, "Oxford University:", "The Aztec Empire:", "1096", "1167", "1428", "200 years"]
    /// Long enough for the menu to offer Save to Notes (it does from 8 words).
    static let bonus = "Another fun bonus from the same timeline: Oxford had already been teaching students for roughly 200 years before the Māori people discovered and settled New Zealand."
    static let typos = "oxford was allready teaching studants when the aztec empire was founded, more then 300 years latter."
}

private extension View {
    /// What every practice page shares: the tasks in callout size, waiting while the page can't work yet.
    func practiceTasks(ready: Bool) -> some View { font(.callout).disabled(!ready) }
}

private var shortcutKey: Text { Text(AppSettings.shared.shortcut.label).bold() }

/// Explain and ask, on the Oxford and Aztec passage.
private struct ExplainStep: View {
    var seen: Set<TourEvent>
    var ready: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StepHeader(title: "Explain and ask", detail: "It works the same in every app: Safari, Chrome, Mail, PDFs, Slack, iMessage, WhatsApp. Try it on the text below.")
                .frame(maxWidth: .infinity)
                .padding(.bottom, -6)
            PracticeBox(text: Practice.article, bold: Practice.bold, size: 13.5, height: 218)
            VStack(alignment: .leading, spacing: 9) {
                Task_(done: seen.contains(.card), text: Text("Select **Aztec Empire** (or **Māori**) and press ") + shortcutKey + Text(". Pick **Explain**, and a card opens right next to it."))
                Task_(done: seen.contains(.ask) || seen.contains(.voice), text: Text("Select the last paragraph, press ") + shortcutKey + Text(" and type a question, like *how did the Māori get to New Zealand?* Or click the mic in the card and say it."))
                Task_(done: false, text: Text("Open citations take you directly to the source sentence. I take care of disallowing cookies. Dive as deep as you want."), tip: true)
                Task_(done: false, text: Text("**Esc** closes a card. Drag a card by its top bar to keep it open."), tip: true)
            }
            .practiceTasks(ready: ready)
        }
    }
}

/// Fixing text you've written, in a box you can type in.
private struct EditStep: View {
    var seen: Set<TourEvent>
    var ready: Bool
    /// The menu when it's on; else the edit shortcut, if that's on.
    private var key: String { Tour.menuOn || !AppSettings.shared.editEnabled ? AppSettings.shared.shortcut.label : AppSettings.shared.editShortcut.label }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepHeader(title: "Fix in place",
                       detail: "Select text you're writing, anywhere, and press \(key). Pick what to do and the text is replaced in place.")
                .frame(maxWidth: .infinity)
            PracticeBox(text: Practice.typos, editable: true, height: 76)
            VStack(alignment: .leading, spacing: 10) {
                Task_(done: seen.contains(.editOpened), text: Text("Select the sentence above, press ") + Text(key).bold() + Text(" and pick **Fix spelling**."))
                Task_(done: seen.contains(.edited), text: Text("Check the change and press **Return** to put it in. Or type your own instruction, like *make it friendlier*."))
                Task_(done: false, text: Text("⌘Z takes it back, as with any typing."), tip: true)
                Task_(done: false, text: Text("You can change the choices in Settings › General › Edit actions."), tip: true)
            }
            .practiceTasks(ready: ready)
            if !Tour.menuOn && !AppSettings.shared.editEnabled {
                Text("Fixing text needs the actions menu or the edit shortcut: turn one on in Settings › General › More shortcuts.").font(.callout).foregroundStyle(.orange)
            }
        }
    }
}

/// Keeping something for later, in the Notes app.
private struct NotesStep: View {
    var seen: Set<TourEvent>
    var ready: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepHeader(title: "Save to Notes",
                       detail: "Found something worth keeping? Select it and send it to the Notes app, with a title and where it came from.")
                .frame(maxWidth: .infinity)
            PracticeBox(text: Practice.bonus, size: 15, height: 76)
            VStack(alignment: .leading, spacing: 10) {
                Task_(done: seen.contains(.noted), text: Text("Select the paragraph above, press ") + shortcutKey + Text(" and pick **Save to Notes**."))
                Task_(done: false, text: Text("The first time, macOS asks to let Ahamingo use Notes. Click **Allow**."), tip: true)
                Task_(done: false, text: Text("Save to Notes shows up when you select a sentence or more."), tip: true)
            }
            .practiceTasks(ready: ready)
        }
    }
}

// MARK: 6. All set

/// A drawn menu bar with the flamingo circled to show where Ahamingo lives. Only generic icons, nobody's own apps.
private struct MenuBarPicture: View {
    var body: some View {
        HStack(spacing: 20) {
            Spacer()
            Image(systemName: "play.circle")
            Image(nsImage: FlamingoArt.menuBarImage())
                .renderingMode(.template)
                .overlay(Ellipse().stroke(Color(red: 1, green: 0.48, blue: 0.27), lineWidth: 2).frame(width: 40, height: 30))
            Image(systemName: "wifi")
            Image(systemName: "magnifyingglass")
            Text("Fri 9:41 AM")
        }
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 8).fill(LinearGradient(colors: [Color(red: 0.23, green: 0.29, blue: 0.39), Color(red: 0.18, green: 0.23, blue: 0.32)], startPoint: .top, endPoint: .bottom)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The menu bar, with the Ahamingo flamingo circled")
    }
}

private struct FinishStep: View {
    @State private var launchAtLogin = LoginItem.isEnabled

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: "You're all set",
                       detail: "You can find me in the menu bar, at the top of your screen. Click me there to open settings, see your previous chats, or take this tour again.")
                .padding(.bottom, -6)
            MenuBarPicture().frame(maxWidth: 640).padding(.bottom, 16)
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Shortcuts").font(.headline)
                    cheat(KeyCaps(label: AppSettings.shared.shortcut.label), Tour.menuOn ? "Explain, fix, ask or save to Notes" : "Look up what's under the pointer")
                    cheat(KeyCaps(keys: ["↑", "↓"]), "Choose an option in the menu")
                    cheat(KeyCaps(keys: ["return"]), "Run the option you chose")
                    cheat(KeyCaps(keys: ["esc"]), "Close the card you're in")
                    cheat(KeyCaps(keys: ["⌘", "+", "−"]), "Zoom a card or page")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Good to know").font(.headline)
                    Text("• Cards stay with the window or tab you opened them in, and hide while you're elsewhere.")
                    Text("• Drag a card to keep it while you look up other things.")
                    Text("• Press \(AppSettings.shared.shortcut.label) on a link to read the page in a preview.")
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            .frame(maxWidth: 640)
            HStack {
                Toggle("Open Ahamingo when you log in", isOn: $launchAtLogin)
                    .toggleStyle(.switch)
                    .onChange(of: launchAtLogin) { _, on in
                        _ = LoginItem.set(on)
                        launchAtLogin = LoginItem.isEnabled
                    }
                Spacer()
                Text("Change the shortcut, or add more, in Settings › General.").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 640)
            .padding(.top, 16)
        }
    }

    private func cheat(_ keys: KeyCaps, _ what: String) -> some View {
        HStack(spacing: 10) {
            keys.frame(width: 96, alignment: .leading)
            Text(what).font(.callout)
        }
    }
}

/// `ContextLens --render-tour <folder> [dark]`: draws every step of the tour to PNGs and exits, for design checks.
@MainActor
enum TourRender {
    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render-tour"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dark = args.contains("dark")
        // Drawn as a new user sees it: one shortcut. register() only lasts for this run, nothing is saved.
        UserDefaults.standard.register(defaults: ["askEnabled": false, "editEnabled": false, "smartEntry": true])
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        GlassBackground.withinWindow = true
        for step in TourStep.allCases {
            let root = TourView(close: {}, step: step).background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: TourView.size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.appearance = app.appearance
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let name = String(format: "%d-%@%@.png", step.rawValue + 1, "\(step)", dark ? "-dark" : "")
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
        }
        exit(0)
    }
}

import AppKit
import AVFoundation
import SwiftUI

// MARK: - Sections

/// The main window's chats, and Settings: four pages down the side, and more that open from a button in one of them (with a way back). Everything most people
/// change is in the four; the others hold what a few people want. `developer` opens with ⌥ in the menu bar menu.
enum SettingsSection: String, CaseIterable, Identifiable {
    case chats = "Chats"
    case general = "General", ai = "AI", style = "Style", privacy = "Privacy"
    case shortcuts = "More shortcuts", editing = "Edit actions", howTo = "How to use Ahamingo"
    case models = "Choose models", tuning = "Fine-tune this personality", health = "Usage"
    case developer = "Developer"

    var id: String { rawValue }
    static let tabs: [SettingsSection] = [.general, .ai, .style, .privacy]

    var icon: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .ai: "brain"
        case .style: "paintpalette"
        case .privacy: "hand.raised"
        default: "gearshape"
        }
    }

    /// The tab a page belongs to; nil for the tabs themselves.
    var parent: SettingsSection? {
        switch self {
        case .chats, .general, .ai, .style, .privacy: nil
        case .shortcuts, .editing, .howTo, .developer: .general
        case .models: .ai
        case .tuning: .style
        case .health: .privacy
        }
    }

    var subtitle: String? {
        switch self {
        case .shortcuts: "Extra keys for people who like them. The main shortcut does all of this too."
        case .editing: "What the menu offers when you select text you can change."
        case .models: "Pick what answers and what edits, instead of one of the three choices."
        case .developer: "For building and testing Ahamingo. Nobody needs these."
        default: nil
        }
    }
}

/// Opens a page of Settings from inside another one.
@MainActor func openSettings(_ s: SettingsSection) {
    NotificationCenter.default.post(name: .showSettingsSection, object: s)
}

/// The app's main window: previous chats and a new one (MainScreen.swift), and Settings in the same place.
struct SettingsView: View {
    static let size = CGSize(width: 960, height: 660)
    static let least = CGSize(width: 800, height: 560)
    @State private var section: SettingsSection
    @ObservedObject private var persona = PersonaStore.shared
    @AppStorage("sideList") private var side = true

    init(initial: SettingsSection = .general) { _section = State(initialValue: initial) }

    var body: some View {
        HStack(spacing: 0) {
            // Settings always shows its pages: they're the way around it, and the way back.
            if side || section != .chats { SideList(section: $section).transition(.move(edge: .leading)) }
            Group {
                if section == .chats {
                    HomePane().overlay(alignment: .topLeading) { sideButton }
                } else {
                    VStack(spacing: 0) {
                        PageHeader(section: section) { if let up = section.parent { section = up } }
                        pane.formStyle(.grouped)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    .frame(maxWidth: 700)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
        .tint(persona.current.color)
        .frame(minWidth: Self.least.width, minHeight: Self.least.height)
        .onReceive(NotificationCenter.default.publisher(for: .showSettingsSection)) { note in
            if let s = note.object as? SettingsSection { section = s }
            else if section == .chats { section = .general }   // Settings was asked for
        }
    }

    private var sideButton: some View {
        Button { withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.2)) { side.toggle() } } label: {
            Image(systemName: "sidebar.left").font(.system(size: 14)).foregroundStyle(.secondary)
                .frame(width: 30, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(side ? "Hide chats" : "Show chats").accessibilityLabel(side ? "Hide chats" : "Show chats")
        .padding(.leading, 10).padding(.top, 2)
    }

    @ViewBuilder private var pane: some View {
        switch section {
        case .chats: EmptyView()
        case .general: GeneralPane()
        case .ai: AIPane()
        case .style: StylePane()
        case .privacy: PrivacyPane()
        case .shortcuts: ShortcutsPane()
        case .editing: EditingPane()
        case .howTo: HowToPane()
        case .models: ModelsPane()
        case .tuning: TuningPane()
        case .health: HealthPane()
        case .developer: DeveloperPane()
        }
    }
}

private struct PageHeader: View {
    let section: SettingsSection
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let parent = section.parent {
                Button(action: back) { Label(parent.rawValue, systemImage: "chevron.left") }
                    .buttonStyle(.plain).foregroundStyle(PersonaStore.active.color).font(.callout)
                    .keyboardShortcut("[", modifiers: .command)
            }
            Text(section.rawValue).font(.system(size: 17, weight: .bold))
            if let subtitle = section.subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22).padding(.vertical, 12)
    }
}

/// A row of choices, each a small tile; the chosen one lights up in the persona's colour.
struct PresetGrid<Item: Identifiable>: View {
    let items: [Item]
    let selected: Item.ID?
    let symbol: (Item) -> String
    let name: (Item) -> String
    var tint: (Item) -> Color? = { _ in nil }
    let pick: (Item) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
            ForEach(items) { item in
                let on = item.id == selected
                let c = tint(item) ?? PersonaStore.active.color
                Button { pick(item) } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            Circle().fill(on ? AnyShapeStyle(c.gradient) : AnyShapeStyle(c.opacity(0.14))).frame(width: 30, height: 30)
                            KindGlyph(symbol: symbol(item), size: 13, weight: .semibold, color: on ? .white : c)
                        }
                        Text(name(item)).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(on ? c.opacity(scheme == .dark ? 0.2 : 0.1) : Color.primary.opacity(0.035)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(on ? c.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: on ? 1.5 : 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
        .animation(.snappy(duration: 0.2), value: selected.map { "\($0)" })
    }
}

// MARK: - AI

/// Three choices that set every model, the key if it's needed, and web search.
struct AIPane: View {
    @State private var tick = 0
    @State private var installed: [String]?
    @AppStorage("webSearch") private var webSearch = true

    var body: some View {
        let _ = tick
        let current = IntelligenceProfile.current
        return Form {
            Section("Who answers") {
                PresetGrid(items: IntelligenceProfile.all, selected: current?.id, symbol: \.symbol, name: \.name) { p in
                    p.apply()
                    tick += 1
                }
                Text(current?.blurb ?? "Your own mix of models. Pick one of these three to start fresh.")
                    .font(.callout).foregroundStyle(.secondary)
                if current?.needsLocal ?? false, let installed, !installed.contains(IntelligenceProfile.localModel) {
                    HStack {
                        Label("This needs a free model on your Mac.", systemImage: "arrow.down.circle").foregroundStyle(.orange)
                        Spacer()
                        Button("Set Up…") { openSettings(.models) }
                    }
                }
            }
            if RoutingTable.usesClaude { ClaudeKeySection() }
            Section {
                Toggle(isOn: $webSearch) {
                    Text("Search the web")
                    Text("For news, people and prices, with links to the pages it used.")
                }
            }
            Section {
                LabeledContent("Pick each model yourself") { Button("Choose Models…") { openSettings(.models) } }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).debounce(for: 0.2, scheduler: RunLoop.main)) { _ in tick += 1 }
        .task { installed = (try? await Ollama.installed()) ?? [] }
    }
}

struct ClaudeKeySection: View {
    @State private var apiKey = AppSettings.shared.apiKey ?? ""
    @State private var problem = ""
    @State private var saved = false

    var body: some View {
        Section {
            HStack {
                SecureField("Claude key", text: $apiKey, prompt: Text("sk-ant-…")).onSubmit(save)
                Button("Paste") {
                    if let s = NSPasteboard.general.string(forType: .string)?.trimmed, !s.isEmpty { apiKey = s; save() }
                }
                Button("Save", action: save)
            }
            HStack {
                Text(!problem.isEmpty ? "Not saved. \(problem)" : KeyVault.shared.usesKeychain ? "Kept in your Mac's Keychain." : "Kept in a file only your account can read.")
                    .foregroundStyle(problem.isEmpty ? Color.secondary : .orange)
                Spacer()
                if saved { Text("Saved").foregroundStyle(.green) }
                Link("Get a key…", destination: URL(string: "https://platform.claude.com/settings/keys")!)
            }
            .font(.caption)
        }
    }

    private func save() {
        do { try AppSettings.shared.saveKey(apiKey); problem = "" } catch { problem = error.localizedDescription; return }
        saved = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { saved = false }
    }
}

/// AI › Choose Models: what answers, what edits, the model on this Mac and where it searches.
struct ModelsPane: View {
    @State private var tick = 0
    @AppStorage("model") private var model = "claude-haiku-5-5"
    @AppStorage("webSearch") private var webSearch = true
    @AppStorage("provider") private var provider = AIProvider.claude.rawValue

    var body: some View {
        Form {
            Section("Cards and questions") {
                Picker("Answer with", selection: $provider) {
                    Text("Claude").tag(AIProvider.claude.rawValue)
                    Text("A model on this Mac").tag(AIProvider.local.rawValue)
                }
                if provider == AIProvider.claude.rawValue {
                    Picker("Claude model", selection: $model) {
                        Text("Haiku 5.5 (fastest)").tag("claude-haiku-5-5")
                        Text("Sonnet 5.5 (balanced)").tag("claude-sonnet-5-5")
                        Text("Opus 5.5 (most capable)").tag("claude-opus-5-5")
                    }
                }
            }
            EditModelSection()
            LocalModelSection()
            Section("Where each job runs now") {
                RoutingTable(refresh: tick)
                Text("On this Mac is free and private. Claude is paid per use, and what you look up is sent to Anthropic for that answer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).debounce(for: 0.2, scheduler: RunLoop.main)) { _ in tick += 1 }
    }
}

/// The model that edits text (moved here from Editing so every model choice is in one place).
struct EditModelSection: View {
    @State private var model = AppSettings.shared.editModel
    @State private var local: [String] = []

    var body: some View {
        Section("Editing text") {
            Picker("Edit with", selection: $model) {
                Text("The same model as cards").tag("")
                Text("Claude Haiku 5.5").tag("claude:claude-haiku-5-5")
                Text("Claude Sonnet 5.5").tag("claude:claude-sonnet-5-5")
                ForEach(local, id: \.self) { Text("\($0) (on this Mac)").tag("local:" + $0) }
                if !model.isEmpty, !model.hasPrefix("claude:"), !local.contains(String(model.dropFirst(6))) {
                    Text(String(model.dropFirst(6)) + " (on this Mac)").tag(model)
                }
            }
            .onChange(of: model) { _, m in AppSettings.shared.editModel = m }
            Text("Rewriting well takes a capable model. Small local models make timid edits; Claude or a local model of 14B or more does much better.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { local = (try? await Ollama.installed()) ?? [] }
        .onReceive(NotificationCenter.default.publisher(for: .intelligenceChanged)) { _ in model = AppSettings.shared.editModel }
    }
}

// MARK: - Style

/// How it talks, looks and moves: pick a personality and see it, then a colour and how lively it is.
struct StylePane: View {
    @ObservedObject private var store = PersonaStore.shared
    @State private var tick = 0

    private var p: Persona { store.current }

    var body: some View {
        let _ = tick
        return Form {
            Section("Personality") {
                PresetGrid(items: store.all, selected: p.id, symbol: \.symbol, name: \.name, tint: { $0.color }) { store.select($0) }
                Text(p.blurb.isEmpty ? "Your own personality." : p.blurb).font(.callout).foregroundStyle(.secondary)
                PersonaPreview(persona: p)
                LabeledContent("Tone, length and voice") { Button("Fine-Tune…") { openSettings(.tuning) } }
            }
            Section {
                ColorPicker("Colour", selection: Binding(get: { p.color }, set: { c in
                    let n = NSColor(c).usingColorSpace(.sRGB) ?? Brand.mark
                    store.edit { $0.tint = [Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent)] }
                }), supportsOpacity: false)
                Picker("Movement and sound", selection: Binding(get: { Experience.matching?.id ?? "" }, set: { id in
                    Experience.preset(id)?.apply()
                    if Experience.preset(id)?.sounds ?? false { CardSounds.shared.play(.fire) }
                    tick += 1
                })) {
                    ForEach(Experience.presets) { Text($0.name).tag($0.id) }
                    if Experience.matching == nil { Text("Your own mix").tag("") }
                }
                TextField("What to call you", text: Binding(get: { p.nickname }, set: { v in store.edit { $0.nickname = v } }),
                          prompt: Text("A name, if you like"))
                Picker("Read answers aloud", selection: Binding(get: { p.voice.speak }, set: { v in store.edit { $0.voice.speak = v } })) {
                    Text("Only when I click the speaker").tag(Persona.Speak.off)
                    Text("The first lines").tag(Persona.Speak.summary)
                    Text("The whole answer").tag(Persona.Speak.whole)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).debounce(for: 0.3, scheduler: RunLoop.main)) { _ in tick += 1 }
    }
}

/// Style › Fine-Tune: the parts of the personality in use.
struct TuningPane: View {
    @ObservedObject private var store = PersonaStore.shared
    @ObservedObject private var speech = PersonaVoice.shared
    @State private var importError: String?
    @State private var voices: [AVSpeechSynthesisVoice] = []

    private var p: Persona { store.current }

    var body: some View {
        Form {
            Section {
                if !p.builtIn { TextField("Name", text: bind(\.name)) }
                Picker("Tone", selection: bind(\.tone)) {
                    ForEach(Persona.Tone.allCases) { Text($0.label).tag($0) }
                }
                LabeledContent("Length") {
                    Slider(value: bind(\.chattiness), in: 0...1, step: 0.05) { EmptyView() } minimumValueLabel: {
                        Text("Brief").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("Chatty").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 280)
                }
                Toggle("Use emoji now and then", isOn: bind(\.emoji))
                TextField("Anything else", text: bind(\.instructions),
                          prompt: Text("Such as: use British spelling"), axis: .vertical)
                    .lineLimit(2...5)
            } header: {
                Text("How it writes")
            } footer: {
                Text(p.builtIn ? "A personality changes the wording, never the facts. Changing \(p.name) saves your own copy."
                     : "A personality changes the wording, never the facts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("How it sounds") {
                Picker("Voice", selection: Binding(get: { p.voice.id ?? "" }, set: { v in store.edit { $0.voice.id = v.isEmpty ? nil : v } })) {
                    Text("System voice").tag("")
                    ForEach(voices, id: \.identifier) { v in
                        Text(v.quality == .enhanced || v.quality == .premium ? "\(v.name) · \(Self.region(v)) · enhanced" : "\(v.name) · \(Self.region(v))")
                            .tag(v.identifier)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Speed")
                    Slider(value: bindVoice(\.rate), in: 0...1, step: 0.05) { EmptyView() } minimumValueLabel: {
                        Image(systemName: "tortoise").foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Image(systemName: "hare").foregroundStyle(.secondary)
                    }
                }
                Button(speech.speaking == "preview" ? "Stop" : "Hear It", systemImage: speech.speaking == "preview" ? "stop.fill" : "play.fill") {
                    if speech.speaking == "preview" { speech.stop() } else { speech.speak(PersonaPreview.spokenSample(p), as: p, key: "preview") }
                }
            }
            Section("Try it") { PersonaPreview(persona: p, canWrite: true) }
            Section {
                HStack {
                    Button("Import…") { importError = store.importFile() }
                    Button("Share…") { store.export() }
                    Spacer()
                    if !p.builtIn { Button("Delete “\(p.name)”", role: .destructive) { store.delete(p); openSettings(.style) } }
                }
                if let importError { Text(importError).font(.caption).foregroundStyle(.orange) }
            }
        }
        .task {
            voices = PersonaVoice.voices
            // A voice saved under an identifier the Mac no longer lists (macOS swaps a voice's compact and
            // super-compact versions when one is downloaded): keep the same voice under its current identifier.
            if let id = p.voice.id, !voices.contains(where: { $0.identifier == id }) {
                let now = PersonaVoice.voice(for: id)?.identifier
                store.edit { $0.voice.id = now }
            }
        }
    }

    static func region(_ v: AVSpeechSynthesisVoice) -> String {
        Locale.current.localizedString(forRegionCode: String(v.language.split(separator: "-").last ?? "")) ?? v.language
    }

    private func bind<T: Equatable>(_ kp: WritableKeyPath<Persona, T>) -> Binding<T> {
        Binding(get: { store.current[keyPath: kp] }, set: { v in store.edit { $0[keyPath: kp] = v } })
    }

    private func bindVoice<T: Equatable>(_ kp: WritableKeyPath<Persona.Voice, T>) -> Binding<T> {
        Binding(get: { store.current.voice[keyPath: kp] }, set: { v in store.edit { $0.voice[keyPath: kp] = v } })
    }
}

/// A card in the persona's colour, glyph and words. The sample is written ahead of time (free); "Write one now"
/// asks the fast model for a real one with the persona's prompt line, so you see exactly what it does.
struct PersonaPreview: View {
    let persona: Persona
    /// Offers to have the model write one in this personality.
    var canWrite = false
    @State private var live: String?
    @State private var writing = false
    @State private var task: Task<Void, Never>?

    static func spokenSample(_ p: Persona) -> String {
        let s = p.sample
        return "\(s.title). \(s.summary)"
    }

    private var markdown: String {
        if let live { return live }
        let s = persona.sample
        return "# \(s.title)\n_\(s.type)_\n\(s.summary)\n" + s.bullets.map { "- **\($0.0):** \($0.1)" }.joined(separator: "\n")
    }

    var body: some View {
        let c = CardContent(markdown)
        let tint = persona.color
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                LinearGradient(colors: [Color(red: 0.93, green: 0.92, blue: 0.89), Color(red: 0.62, green: 0.67, blue: 0.74)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Text(writing ? persona.working : "Safari · a call that felt laggy").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                        Spacer()
                        if writing { ProgressView().controlSize(.mini) }
                    }
                    Text(c.title ?? "").font(.system(size: 17, weight: .bold))
                    if let k = c.kind {
                        Text(([k.label] + [c.identity].compactMap { $0 }).joined(separator: " · "))
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                    }
                    ForEach(Array(c.body.map(\.trimmed).filter { !$0.isEmpty }.prefix(5).enumerated()), id: \.offset) { _, line in
                        if line.hasPrefix("- ") {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Circle().fill(tint.opacity(0.8)).frame(width: 4, height: 4)
                                Text(LocalizedStringKey(String(line.dropFirst(2)))).font(.system(size: 11.5))
                            }
                        } else {
                            Text(LocalizedStringKey(line)).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
                .frame(width: 360, alignment: .leading)
                .background(CardBackdrop(accent: tint, inWindow: true).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                .padding(.vertical, 16)
                .animation(Motion.appear().animation, value: persona.id)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            if canWrite { HStack {
                Button(writing ? "Stop" : "Write One Now", systemImage: writing ? "stop.fill" : "pencil") { writing ? stop() : write() }
                if live != nil { Button("Back to the sample") { live = nil } }
                Spacer()
                Text(cost).font(.caption).foregroundStyle(.secondary)
            } }
        }
        .onChange(of: persona) { live = nil; stop() }
    }

    private var cost: String {
        AppSettings.shared.provider == .local ? "Uses \(AppSettings.shared.localModel) on this Mac, free."
            : "One short Claude Haiku request, under a cent."
    }

    private func stop() { task?.cancel(); task = nil; writing = false }

    private func write() {
        guard let client = AppSettings.shared.makeTermClient()?.logged("persona-sample", LogContext()) else { live = "_Choose who answers under AI first._"; return }
        var ctx = CapturedContext(appName: "Safari")
        ctx.selection = "latency"
        ctx.windowTitle = "Why did our video call lag? - Team notes"
        ctx.pageText = "Why did our video call lag? The latency to the meeting server was over 300 ms during the afternoon."
        let system = Prompt.system + persona.promptLine + "\nDon't use web search for this one; answer from what you know."
        var o: [String: Any] = ["max_tokens": 500]
        if client.model.hasPrefix("claude") { o["thinking"] = ["type": "disabled"]; o["output_config"] = ["effort": "low"] }
        writing = true
        live = ""
        task = Task {
            var text = ""
            do {
                try await client.stream(system: system, messages: [["role": "user", "content": Prompt.userContent(for: ctx)]], overrides: o) { e in
                    if case .text(let s) = e { text += s; live = SourceLinks.plain(text) }
                }
            } catch {
                if !Task.isCancelled { live = "_Couldn't write a sample: \(error.localizedDescription)_" }
            }
            writing = false
        }
    }
}

// MARK: - General

struct GeneralPane: View {
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError: String?
    @AppStorage("linkOpening") private var linkOpening = LinkOpening.preview.rawValue

    var body: some View {
        Form {
            Section {
                ShortcutRecorder()
                Text("Point at something, or select it, and press this. It works in every app.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("More shortcuts") { Button("Set Up…") { openSettings(.shortcuts) } }
            }
            Section {
                LabeledContent("Edit actions, like Fix spelling and Tighten") { Button("Edit List…") { openSettings(.editing) } }
                Picker("Open links in", selection: $linkOpening) {
                    Text("A preview by the pointer").tag(LinkOpening.preview.rawValue)
                    Text("My browser").tag(LinkOpening.browser.rawValue)
                    Text("A preview, except in browsers").tag(LinkOpening.auto.rawValue)
                }
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        loginError = LoginItem.set(on)
                        launchAtLogin = LoginItem.isEnabled
                    }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.orange) }
            }
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: FlamingoArt.iconImage).resizable().frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Ahamingo").fontWeight(.semibold)
                        Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("How to Use It…") { openSettings(.howTo) }
                }
            }
        }
    }
}

struct ShortcutsPane: View {
    @AppStorage("holdToHighlight") private var holdToHighlight = false
    @State private var askEnabled = AppSettings.shared.askEnabled
    @State private var editEnabled = AppSettings.shared.editEnabled

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $holdToHighlight) {
                    Text("Hold \(AppSettings.shared.shortcut.label) to underline things worth looking up")
                    Text("Names and unfamiliar words in the window in front.")
                }
            }
            Section {
                Toggle("Ask your own question", isOn: $askEnabled)
                    .onChange(of: askEnabled) { _, on in AppSettings.shared.askEnabled = on }
                if askEnabled { ShortcutRecorder(kind: .ask) }
            }
            Section {
                Toggle("Edit the text you selected", isOn: $editEnabled)
                    .onChange(of: editEnabled) { _, on in AppSettings.shared.editEnabled = on }
                if editEnabled { ShortcutRecorder(editing: true) }
            }
        }
    }
}

struct HowToPane: View {
    private var tips: [(String, String)] {
        let s = AppSettings.shared
        return [("text.magnifyingglass", "Point at a name, company or word and press \(s.shortcut.label)."),
                ("text.bubble", s.askEnabled ? "To ask your own question, just start typing, or press \(s.askShortcut.label)." : "To ask your own question, just start typing."),
                ("pencil", "Select text you're writing and press \(s.shortcut.label) to fix, shorten or rewrite it."),
                ("link", "Point at a link to see the page without leaving yours."),
                ("square.on.square", "Select words inside a card and press \(s.shortcut.label) to look them up too."),
                ("plus.magnifyingglass", "⌘+ and ⌘− make a card or a page bigger or smaller."),
                ("pin", "Drag a card by its top to keep it. Esc closes it."),
                ("macwindow", "Cards stay with the window you opened them in, and hide while you're elsewhere.")]
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    FlamingoView(size: 84)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Oh, I get it.").font(.title2.bold())
                        Text("Point at it. Know what it is.").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                ForEach(tips, id: \.1) { t in
                    Label { Text(t.1) } icon: { Image(systemName: t.0).foregroundStyle(PersonaStore.active.color) }
                }
            }
        }
    }
}

// MARK: - Privacy

struct PrivacyPane: View {
    @AppStorage("includeScreenshot") private var screenshot = true
    @AppStorage("saveCards") private var save = true
    @AppStorage("metricsEnabled") private var metrics = true
    @AppStorage("logInteractions") private var logging = false
    @AppStorage("rejectCookies") private var rejectCookies = true
    @State private var confirm = false
    @State private var deleted = false

    var body: some View {
        Form {
            PermissionRows()
            Section {
                Toggle(isOn: $screenshot) {
                    Text("Send a small picture around the pointer")
                    Text("Helps with images and PDFs. It goes only to whoever answers.")
                }
                Text(RoutingTable.usesClaude
                     ? "Ahamingo looks at your screen only when you press a shortcut. What you look up goes to Claude for that answer."
                     : "Ahamingo looks at your screen only when you press a shortcut. Everything stays on this Mac, except the words it searches the web for and feedback you send.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("What it sees")
            }
            Section("Page previews") {
                Toggle(isOn: $rejectCookies) {
                    Text("Say no to cookies for me")
                    Text("Answers cookie pop-ups with the fewest cookies the site allows.")
                }
            }
            Section {
                Toggle("Keep previous chats", isOn: $save)
                    // The menu's memory of what you picked holds a few words of what you selected, so it follows this one.
                    .onChange(of: save) { _, on in UserDefaults.standard.set(on, forKey: "smartHistory") }
                LabeledContent {
                    Button("See Usage…") { openSettings(.health) }
                    Toggle("Keep usage stats", isOn: $metrics).labelsHidden().toggleStyle(.switch)
                } label: {
                    Text("Keep usage stats")
                    Text("Counts and timings. No text.")
                }
                HStack {
                    Text(deleted ? "Deleted." : "Nothing here is uploaded, unless you send feedback on an answer.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Delete It All…", role: .destructive) { confirm = true }
                }
            } header: {
                Text("What it keeps, on this Mac")
            }
        }
        .confirmationDialog("Delete everything Ahamingo remembers?", isPresented: $confirm) {
            Button("Delete It All", role: .destructive) {
                CardHistory.shared.deleteAll()
                SmartHistory.shared.forget()
                UserDefaults.standard.removeObject(forKey: "askHistory")
                Metrics.shared.clear()
                deleted = true
            }
        } message: {
            Text("Your previous chats, past questions, menu picks and usage stats. This can't be undone. Your settings and keys stay."
                 + (logging ? " The interaction log has its own button, under Developer." : ""))
        }
    }
}

// MARK: - Developer

/// Opened with ⌥ in the menu bar menu. The interaction log, and the settings that are now decided for everyone:
/// what someone changed before still counts, and this is where to change it back.
struct DeveloperPane: View {
    @AppStorage("motion") private var motion = 1.0
    @AppStorage("soundPitch") private var pitch = 1.0
    @AppStorage("hoverPreviews") private var hoverPreviews = true
    @AppStorage("hoverDelay") private var hoverDelay = 0.4

    var body: some View {
        Form {
            InteractionLogSection()
            // Open source search is set up by itself; picking another one is for testing.
            Section("Where the model on this Mac searches") { SearchSection() }
            Section {
                LabeledContent("Everything Ahamingo keeps") {
                    Button("Show in Finder") {
                        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                            .appendingPathComponent("Context Lens", isDirectory: true)
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                }
            }
            SmartEntrySection()
            CardOpeningSection()
            Section("Motion and sound") {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Motion")
                        Spacer()
                        Text(motion < 0.05 ? "Still" : motion < 0.85 ? "Gentle" : motion < 1.2 ? "Normal" : "Lively")
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $motion, in: 0...1.6, step: 0.1) { EmptyView() } minimumValueLabel: {
                        Text("Still").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("Lively").font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sound")
                    Slider(value: $pitch, in: 0.8...1.25, step: 0.05) { EmptyView() } minimumValueLabel: {
                        Text("Warm").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("Bright").font(.caption).foregroundStyle(.secondary)
                    }
                    .onChange(of: pitch) { CardSounds.shared.play(.fire) }
                }
            }
            Section("Links in cards") {
                Toggle("Open a card's source links when you hover over them", isOn: $hoverPreviews)
                LabeledContent("Hover delay") {
                    Slider(value: $hoverDelay, in: 0.2...1.5, step: 0.1).frame(width: 240)
                    Text(String(format: "%.1f s", hoverDelay)).monospacedDigit()
                }
                .disabled(!hoverPreviews)
            }
            TypingExperienceSection()
            VoiceSettingsSection()
        }
    }
}

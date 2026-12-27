import AppKit
import Combine
import Security
import ServiceManagement
import Speech
import SwiftUI

/// Where a link under the pointer opens (defaults `linkOpening`).
enum LinkOpening: String, CaseIterable, Identifiable {
    case preview
    /// In a browser, follow the link there; in any other app, preview it.
    case auto
    case browser

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: "Shows it in Ahamingo, except in a browser"
        case .preview: "Shows the page in Ahamingo"
        case .browser: "Opens it in the browser"
        }
    }

    func usesBrowser(from front: NSRunningApplication?, for url: URL) -> Bool {
        switch self {
        case .auto: front.map { Self.isBrowser($0, for: url) } ?? false
        case .preview: false
        case .browser: true
        }
    }

    static func isBrowser(_ app: NSRunningApplication, for url: URL) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: url).contains { Bundle(url: $0)?.bundleIdentifier == id }
    }
}

final class AppSettings {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    var model: String {
        get { defaults.string(forKey: "model") ?? "claude-haiku-5-5" }
        set { defaults.set(newValue, forKey: "model") }
    }

    var provider: AIProvider {
        AIProvider(rawValue: defaults.string(forKey: "provider") ?? "") ?? .claude
    }

    /// The open source model in Ollama, such as gemma4:26b.
    var localModel: String { defaults.string(forKey: "localModel") ?? "" }

    var isReady: Bool { makeClient() != nil }

    /// What answers lookups, or nil until it's set up.
    func makeClient() -> (any LLMClient)? {
        switch provider {
        case .local:
            return localModel.isEmpty ? nil : OllamaClient(model: localModel, webSearch: webSearch)
        case .claude:
            guard let apiKey, !apiKey.isEmpty else { return nil }
            return ClaudeClient(apiKey: apiKey, model: model, webSearch: webSearch)
        }
    }

    /// What picks the terms to underline: always the fastest Claude model, or the open source one.
    func makeTermClient() -> (any LLMClient)? {
        switch provider {
        case .local:
            return localModel.isEmpty ? nil : OllamaClient(model: localModel, webSearch: false)
        case .claude:
            guard let apiKey, !apiKey.isEmpty else { return nil }
            return ClaudeClient(apiKey: apiKey, model: TermFinder.model, webSearch: false)
        }
    }

    /// What edits text: the chosen model, without web search.
    /// Edits can use their own model (defaults `editModel`): "claude:<id>" or "local:<name>"; empty is the cards' model.
    var editModel: String {
        get { defaults.string(forKey: "editModel") ?? "" }
        set { defaults.set(newValue, forKey: "editModel") }
    }

    func makeEditClient() -> (any LLMClient)? {
        if editModel.hasPrefix("local:") { return OllamaClient(model: String(editModel.dropFirst(6)), webSearch: false) }
        if editModel.hasPrefix("claude:") {
            guard let apiKey, !apiKey.isEmpty else { return nil }
            return ClaudeClient(apiKey: apiKey, model: String(editModel.dropFirst(7)), webSearch: false)
        }
        switch provider {
        case .local:
            return localModel.isEmpty ? nil : OllamaClient(model: localModel, webSearch: false)
        case .claude:
            guard let apiKey, !apiKey.isEmpty else { return nil }
            return ClaudeClient(apiKey: apiKey, model: model, webSearch: false)
        }
    }

    var webSearch: Bool {
        get { defaults.object(forKey: "webSearch") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "webSearch") }
    }

    var shortcut: Shortcut {
        get {
            guard let d = defaults.data(forKey: "shortcut"), let sc = try? JSONDecoder().decode(Shortcut.self, from: d)
            else { return .default }
            return sc
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "shortcut")
            NotificationCenter.default.post(name: .shortcutChanged, object: nil)
        }
    }

    /// Edit mode: fix or rewrite the selected text with its own shortcut.
    var editEnabled: Bool {
        get { defaults.object(forKey: "editEnabled") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "editEnabled")
            NotificationCenter.default.post(name: .shortcutChanged, object: nil)
        }
    }

    var editShortcut: Shortcut {
        get {
            guard let d = defaults.data(forKey: "editShortcut"), let sc = try? JSONDecoder().decode(Shortcut.self, from: d)
            else { return .editDefault }
            return sc
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "editShortcut")
            NotificationCenter.default.post(name: .shortcutChanged, object: nil)
        }
    }

    /// Ask: a shortcut that opens a card waiting for your question about what's under the pointer.
    var askEnabled: Bool {
        get { defaults.object(forKey: "askEnabled") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "askEnabled")
            NotificationCenter.default.post(name: .shortcutChanged, object: nil)
        }
    }

    var askShortcut: Shortcut {
        get {
            guard let d = defaults.data(forKey: "askShortcut"), let sc = try? JSONDecoder().decode(Shortcut.self, from: d)
            else { return .askDefault }
            return sc
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "askShortcut")
            NotificationCenter.default.post(name: .shortcutChanged, object: nil)
        }
    }

    var linkOpening: LinkOpening {
        LinkOpening(rawValue: defaults.string(forKey: "linkOpening") ?? "") ?? .preview
    }

    /// Open a card's source links on hover (else only on click / ⌘`).
    var hoverPreviews: Bool {
        get { defaults.object(forKey: "hoverPreviews") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "hoverPreviews") }
    }

    var hoverDelay: Double {
        get { defaults.object(forKey: "hoverDelay") as? Double ?? 0.4 }
        set { defaults.set(newValue, forKey: "hoverDelay") }
    }

    /// Holding the shortcut underlines the terms worth looking up in the front window.
    var holdToHighlight: Bool {
        get { defaults.object(forKey: "holdToHighlight") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "holdToHighlight") }
    }

    /// Language for voice follow-ups (a locale identifier such as en-IN); nil follows the system.
    var voiceLocale: String? {
        get { defaults.string(forKey: "voiceLocale").flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue ?? "", forKey: "voiceLocale") }
    }

    var includeScreenshot: Bool {
        get { defaults.object(forKey: "includeScreenshot") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "includeScreenshot") }
    }

    /// Cached after the first read so the hotkey never touches storage.
    private var cachedKey: String?

    /// In the Keychain (KeyVault).
    var apiKey: String? {
        if let cachedKey { return cachedKey }
        let saved = KeyVault.shared.read(.claude).map { String(decoding: $0, as: UTF8.self).trimmed } ?? ""
        cachedKey = saved.isEmpty ? ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] : saved
        return cachedKey
    }

    func saveKey(_ key: String) throws {
        let key = key.trimmed
        try KeyVault.shared.write(.claude, key.isEmpty ? nil : Data(key.utf8))
        cachedKey = key.isEmpty ? nil : key
    }
}

// MARK: - Settings window

/// The mic's right-click menu: what language you speak. The short list is your Mac's languages and the main kinds of
/// English, since matching your accent helps; the full list is under Developer.
struct VoiceLanguageMenu: View {
    @AppStorage("voiceLocale") private var locale = ""

    static var short: [String] {
        var ids: [String] = []
        let mine = Locale.preferredLanguages.map { Locale(identifier: $0) }.filter { $0.region != nil }.map(\.identifier)
        for id in mine + ["en-US", "en-GB", "en-IN", "en-AU"] {
            let id = id.replacingOccurrences(of: "_", with: "-")
            if !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    var body: some View {
        Picker("I speak", selection: $locale) {
            Text("Same as my Mac").tag("")
            ForEach(Self.short + (locale.isEmpty || Self.short.contains(locale) ? [] : [locale]), id: \.self) { id in
                Text(Locale.current.localizedString(forIdentifier: id) ?? id).tag(id)
            }
        }
        .pickerStyle(.inline)
    }
}

/// Voice follow-ups: the language the recognizer listens for (accents are picked up better
/// when it matches, e.g. English (India)).
struct VoiceSettingsSection: View {
    @State private var locale = AppSettings.shared.voiceLocale ?? ""
    @State private var locales: [Locale] = []
    @State private var installed: Set<String> = []

    var body: some View {
        Section("Voice follow-ups") {
            Picker("Language", selection: $locale) {
                Text("Same as macOS (\(Locale.current.localizedString(forIdentifier: Locale.current.identifier) ?? Locale.current.identifier))").tag("")
                ForEach(locales, id: \.identifier) { l in
                    let name = Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier
                    Text(installed.contains(l.identifier) ? name : "\(name) · downloads on first use").tag(l.identifier)
                }
            }
            .onChange(of: locale) { _, v in AppSettings.shared.voiceLocale = v.isEmpty ? nil : v }
            Text("Click the mic in a card's follow-up bar and ask. It sends when you pause; Esc cancels. Speech is turned into text on this Mac and is free. Pick your variety of English (for example India or UK) for better results with your accent.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task {
            if #available(macOS 26.0, *) {
                let all = await SpeechTranscriber.supportedLocales
                installed = Set(await SpeechTranscriber.installedLocales.map(\.identifier))
                locales = all.sorted {
                    (Locale.current.localizedString(forIdentifier: $0.identifier) ?? "") <
                    (Locale.current.localizedString(forIdentifier: $1.identifier) ?? "")
                }
            } else {
                locales = SFSpeechRecognizer.supportedLocales().sorted { $0.identifier < $1.identifier }
            }
        }
    }
}

/// Settings › Privacy & permissions: live status of each permission.
struct PermissionRows: View {
    @State private var axTrusted = AXIsProcessTrusted()
    @State private var screenOK = CGPreflightScreenCaptureAccess()
    @State private var micOK = MicCapture.status == .authorized
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            Section("Permissions") {
                row("Accessibility", "Reads the text under your pointer. Required.", ok: axTrusted) {
                    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                    openPane("Privacy_Accessibility")
                }
                row("Microphone", "For asking follow-ups by voice. Optional.", ok: micOK) {
                    if MicCapture.status == .notDetermined {
                        Task { _ = await VoicePermissions.request() }
                    } else {
                        openPane("Privacy_Microphone")
                    }
                }
                row("Screen Recording", "A small screenshot around the pointer for apps that hide their text. Optional.", ok: screenOK) {
                    if !ScreenSnapshot.requestPermission() { openPane("Privacy_ScreenCapture") }
                }
                if !axTrusted || !screenOK || !micOK {
                    Text("Already on in System Settings? Turn it off and on again there.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onReceive(timer) { _ in
            axTrusted = AXIsProcessTrusted()
            screenOK = CGPreflightScreenCaptureAccess()
            micOK = MicCapture.status == .authorized
        }
    }

    private func row(_ title: String, _ detail: String, ok: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if ok { Text("On").foregroundStyle(.secondary) } else { Button("Grant…", action: action) }
        }
    }

    private func openPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Click, then press the new shortcut. Esc cancels.
struct ShortcutRecorder: View {
    let kind: ShortcutKind
    @State private var shortcut: Shortcut
    @State private var recording = false
    @State private var message: String?
    @State private var monitor: Any?
    @ObservedObject private var status = HotKeyStatus.shared

    init(kind: ShortcutKind = .lookup) {
        self.kind = kind
        _shortcut = State(initialValue: kind.current)
    }

    /// The edit shortcut rather than the lookup one.
    init(editing: Bool) { self.init(kind: editing ? .edit : .lookup) }

    private var registered: Bool {
        switch kind {
        case .lookup: status.registered
        case .ask: status.askRegistered
        case .edit: status.editRegistered
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(kind.title)
                Spacer()
                Button(action: toggle) {
                    Text(recording ? "Press a shortcut…" : shortcut.label)
                        .frame(minWidth: 120)
                        .monospaced()
                }
                .controlSize(.large)
                if shortcut != kind.standard {
                    Button("Reset") { apply(kind.standard) }
                }
            }
            HStack(spacing: 6) {
                Text("Suggestions:").font(.caption).foregroundStyle(.secondary)
                ForEach(kind.suggestions, id: \.label) { sc in
                    Button(sc.label) { apply(sc) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(sc == shortcut)
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
            } else if let c = shortcut.conflict {
                Text("\(shortcut.label) is also macOS's shortcut for \(c). Ahamingo takes it over while it's running.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !registered {
                Text("macOS didn't accept \(shortcut.label). Another app may already use it; pick a different one.")
                    .font(.caption).foregroundStyle(.red)
            }
        }
        .onDisappear(perform: stop)
    }

    private func toggle() { recording ? stop() : start() }

    private func start() {
        message = nil
        recording = true
        NotificationCenter.default.post(name: .shortcutRecording, object: true)   // pause the global hotkey
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(53) && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stop()                         // Esc cancels
                return nil
            }
            let sc = Shortcut(event: event)
            if !sc.hasRequiredModifier {
                message = "Include ⌘, ⌥ or ⌃ so the shortcut doesn't get in the way of typing."
                return nil
            }
            apply(sc)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            NotificationCenter.default.post(name: .shortcutRecording, object: false)
        }
    }

    private func apply(_ sc: Shortcut) {
        stop()
        // One key, one job: don't take a shortcut another of Ahamingo's (turned-on) shortcuts already has.
        if let other = ShortcutKind.allCases.first(where: { $0 != kind && $0.enabled && $0.current == sc }) {
            message = "\(sc.label) is already the shortcut for \(other.noun)."
            return
        }
        message = nil
        shortcut = sc
        kind.current = sc
    }
}

/// Launch at login via SMAppService.
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns an error message, or nil on success.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if on && SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
                return "Approve Ahamingo in System Settings → General → Login Items."
            }
            return nil
        } catch {
            return "Couldn't change this: \(error.localizedDescription)"
        }
    }
}

extension Notification.Name {
    /// Switches the main window to a section (object: SettingsSection).
    static let showSettingsSection = Notification.Name("ContextLens.showSettingsSection")
}


/// Settings › Shortcuts › One shortcut: the action menu (SmartMenu.swift) and who helps it guess.
struct SmartEntrySection: View {
    @AppStorage("smartEntry") private var enabled = true
    @AppStorage("smartRanker") private var ranker = "local:gemma4:26b"
    @AppStorage("smartAsk") private var when = "unsure"
    @AppStorage("smartScreenshot") private var screenshot = true
    @AppStorage("smartHistory") private var history = true
    @State private var installed: [String] = []
    @State private var forgotten = false

    var body: some View {
        Section("One shortcut") {
            Toggle("Suggest what to do when you press \(AppSettings.shared.shortcut.label)", isOn: $enabled)
            Text("Ahamingo looks at what's in front of you only when you press the shortcut: the app, the page, what you selected and whether you can edit it. It shows the few things you most likely want (explain, summarize, fix, tighten, translate, ask) by the pointer or the selection. Nothing runs until you pick. Off: the shortcut opens the card as before.")
                .font(.caption).foregroundStyle(.secondary)
            if enabled {
                Picker("Help it guess with", selection: $ranker) {
                    Text("Nothing (instant guesses only)").tag("off")
                    ForEach(models, id: \.self) { m in Text("\(m) (on this Mac)").tag("local:" + m) }
                    Text("Claude Haiku (paid, per press)").tag("claude")
                }
                Picker("Ask the model", selection: $when) {
                    Text("When the guess is unclear").tag("unsure")
                    Text("Every time").tag("always")
                    Text("Never").tag("never")
                }
                .disabled(ranker == "off")
                if ranker.hasPrefix("local:") {
                    Toggle("Let it see a small picture around the pointer", isOn: $screenshot)
                }
                Toggle("Learn from what I pick (kept on this Mac)", isOn: $history)
                HStack {
                    Text(forgotten ? "Forgotten." : "The last 200 picks: the app, the window's title and a few words of what you selected.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Forget") { SmartHistory.shared.forget(); forgotten = true }
                }
            }
        }
        .task {
            installed = (try? await Ollama.installed()) ?? []
        }
    }

    private var models: [String] {
        var m = installed
        if ranker.hasPrefix("local:") { let cur = String(ranker.dropFirst(6)); if !m.contains(cur) { m.insert(cur, at: 0) } }
        return m
    }
}

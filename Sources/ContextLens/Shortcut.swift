import AppKit
import Carbon.HIToolbox

/// A global hotkey: Carbon key code + Carbon modifier mask, with a readable label.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// The one shortcut new users learn: it opens the actions menu (explain, edit, ask…) for what's under the pointer.
    /// ⌘1. This is the only place the default is set: the tour, Settings and the cheat sheet all read it from here.
    /// (Browsers use ⌘1 for their first tab; Ahamingo takes it over everywhere.)
    static let `default` = Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey))

    /// ⌥`, the default before ⌘1: kept for people who set Ahamingo up before the change.
    static let classic = Shortcut(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(optionKey))

    /// Editing: ⌥⇧`, the lookup shortcut plus ⇧.
    static let editDefault = Shortcut(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(optionKey | shiftKey))

    /// Ready-made choices offered in Settings.
    /// Ask: ⌃⌥A opens a card that waits for your question. Plain ⌥A would type "å".
    static let askDefault = Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | optionKey))


    static let suggestions: [Shortcut] = [
        .default,
        .classic,
        Shortcut(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(controlKey)),
        Shortcut(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(cmdKey)),
        Shortcut(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(optionKey | cmdKey)),
    ]

    static let editSuggestions: [Shortcut] = [
        .editDefault,
        Shortcut(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(controlKey | shiftKey)),
        Shortcut(keyCode: UInt32(kVK_ANSI_E), modifiers: UInt32(optionKey | cmdKey)),
    ]

    static let askSuggestions: [Shortcut] = [
        .askDefault,
        Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey)),
        Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey | cmdKey)),
        Shortcut(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(controlKey | optionKey)),
    ]

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        var m: UInt32 = 0
        let f = event.modifierFlags
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        modifiers = m
    }

    var hasRequiredModifier: Bool {
        modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
    }

    var label: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    /// Shortcuts macOS (or nearly every app) already uses. Ahamingo takes over a global hotkey
    /// everywhere, so these are worth a warning.
    var conflict: String? {
        let cmd = UInt32(cmdKey), opt = UInt32(optionKey), ctl = UInt32(controlKey), sh = UInt32(shiftKey)
        let table: [(Int, UInt32, String)] = [
            (kVK_ANSI_Grave, cmd, "switching between windows of the same app"),
            (kVK_ANSI_Grave, cmd | sh, "switching between windows of the same app"),
            (kVK_Space, cmd, "Spotlight"),
            (kVK_Space, cmd | opt, "Finder search"),
            (kVK_Space, ctl, "switching keyboard input source"),
            (kVK_Space, ctl | cmd, "the emoji & symbols picker"),
            (kVK_Tab, cmd, "the app switcher"),
            (kVK_ANSI_3, cmd | sh, "screenshots"), (kVK_ANSI_4, cmd | sh, "screenshots"), (kVK_ANSI_5, cmd | sh, "screenshots"),
            (kVK_ANSI_Q, cmd, "Quit"), (kVK_ANSI_W, cmd, "Close window"), (kVK_ANSI_H, cmd, "Hide"), (kVK_ANSI_M, cmd, "Minimize"),
            (kVK_ANSI_C, cmd, "Copy"), (kVK_ANSI_V, cmd, "Paste"), (kVK_ANSI_X, cmd, "Cut"), (kVK_ANSI_Z, cmd, "Undo"),
            (kVK_ANSI_A, cmd, "Select All"), (kVK_ANSI_S, cmd, "Save"), (kVK_ANSI_F, cmd, "Find"), (kVK_ANSI_T, cmd, "New Tab"),
            (kVK_ANSI_N, cmd, "New Window"), (kVK_ANSI_O, cmd, "Open"), (kVK_ANSI_P, cmd, "Print"), (kVK_ANSI_L, cmd, "the browser address bar"),
            (kVK_ANSI_R, cmd, "Reload"), (kVK_ANSI_Comma, cmd, "Settings in most apps"),
            (kVK_ANSI_A, opt, "typing å"),
            (kVK_ANSI_Q, cmd | ctl, "Lock Screen"), (kVK_UpArrow, ctl, "Mission Control"), (kVK_DownArrow, ctl, "App Exposé"),
        ]
        return table.first { UInt32($0.0) == keyCode && $0.1 == modifiers }?.2
    }

    static func keyName(_ code: UInt32) -> String {
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_ANSI_Grave: "`",
        ]
        if let s = special[Int(code)] { return s }
        // Ask the current keyboard layout what the key types.
        if let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var len = 0
            let status = data.withUnsafeBytes { raw -> OSStatus in
                guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
                return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                      OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
            }
            if status == noErr, len > 0 { return String(utf16CodeUnits: chars, count: len).uppercased() }
        }
        return "Key \(code)"
    }
}

extension Notification.Name {
    static let shortcutChanged = Notification.Name("ContextLens.shortcutChanged")
    static let shortcutRecording = Notification.Name("ContextLens.shortcutRecording")   // object: Bool
}

/// Whether the current hotkey registered, for Settings to show.
@MainActor
final class HotKeyStatus: ObservableObject {
    static let shared = HotKeyStatus()
    @Published var registered = true
    @Published var editRegistered = true
    @Published var askRegistered = true
}

/// Which of Ahamingo's shortcuts a recorder sets.
enum ShortcutKind: CaseIterable {
    case lookup, ask, edit

    var title: String {
        switch self {
        case .lookup: SmartSettings.enabled ? "Open the actions menu: explain, fix, ask" : "Look up what's under the pointer"
        case .ask: "Ask about what's under the pointer"
        case .edit: "Edit the selected text"
        }
    }
    /// What it's called in "already the shortcut for …".
    var noun: String {
        switch self {
        case .lookup: "lookups"
        case .ask: "asking"
        case .edit: "editing"
        }
    }
    var standard: Shortcut {
        switch self {
        case .lookup: .default
        case .ask: .askDefault
        case .edit: .editDefault
        }
    }
    var suggestions: [Shortcut] {
        switch self {
        case .lookup: Shortcut.suggestions
        case .ask: Shortcut.askSuggestions
        case .edit: Shortcut.editSuggestions
        }
    }

    @MainActor var enabled: Bool {
        switch self {
        case .lookup: true
        case .ask: AppSettings.shared.askEnabled
        case .edit: AppSettings.shared.editEnabled
        }
    }

    @MainActor var current: Shortcut {
        get {
            switch self {
            case .lookup: AppSettings.shared.shortcut
            case .ask: AppSettings.shared.askShortcut
            case .edit: AppSettings.shared.editShortcut
            }
        }
        nonmutating set {
            switch self {
            case .lookup: AppSettings.shared.shortcut = newValue
            case .ask: AppSettings.shared.askShortcut = newValue
            case .edit: AppSettings.shared.editShortcut = newValue
            }
        }
    }

    @MainActor var registered: Bool {
        let s = HotKeyStatus.shared
        switch self {
        case .lookup: return s.registered
        case .ask: return s.askRegistered
        case .edit: return s.editRegistered
        }
    }
}

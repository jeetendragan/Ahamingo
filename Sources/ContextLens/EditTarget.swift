import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// The text an edit is about and where it lives, read when the edit shortcut is pressed.
struct EditTarget: @unchecked Sendable {
    /// How the selection was read; it's read the same way again just before it's replaced.
    enum How {
        case accessibility
        case copy
        /// Nothing was selected: the paragraph around the caret (its range, and the caret to put back on cancel).
        case paragraph(CFRange, caret: CFRange)
    }
    /// Whether ⌘V there would replace the selection.
    enum Place { case editable, readOnly, terminal }

    var pid: pid_t = 0
    var appName = ""
    var text = ""
    var how = How.copy
    var place = Place.editable
    var element: AXUIElement?
    /// The selected text on screen, as the app reports it. Top-left origin, like `field` and `window`.
    var rect: CGRect?
    /// The app reports exactly where its text is. Chromium doesn't.
    var rectIsExact = false
    /// The selection's bold, italic, underline and links, when it has any: kept through the edit.
    var rich: RichText?
    /// What the text is in, and that one's window.
    var field: CGRect?, window: CGRect?
}

enum EditCaptureError: Error {
    case noAccess, nothingSelected, secure, tooLong(Int)

    var message: String {
        switch self {
        case .noAccess: "Ahamingo needs the Accessibility permission to read and replace text. Turn it on in System Settings › Privacy & Security › Accessibility."
        case .nothingSelected: "Select some text first, then press \(AppSettings.shared.editShortcut.label)."
        case .secure: "This is a password field, so Ahamingo leaves it alone."
        case .tooLong(let n): "That's \(n.formatted()) characters. Select up to \(EditPrompt.maxChars.formatted()) at a time."
        }
    }
}

/// Reads and replaces the selection in another app. Everything here but `Paster` runs off the main thread.
enum EditCapture {
    private static let terminals = [
        "com.apple.Terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "dev.warp.", "com.mitchellh.ghostty",
        "org.alacritty", "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm", "com.raphaelamorim.rio",
    ]

    static func read(pid: pid_t) -> Result<EditTarget, EditCaptureError> {
        guard AXIsProcessTrusted() else { return .failure(.noAccess) }
        if ContextCapture.enableWebAccessibility(pid) { usleep(300_000) }

        let app = NSRunningApplication(processIdentifier: pid)
        let bundle = app?.bundleIdentifier ?? ""
        var t = EditTarget()
        t.pid = pid
        t.appName = ContextCapture.cleanName(app?.localizedName ?? "")

        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.6)
        var el = AX.element(ax, kAXFocusedUIElementAttribute)
        if el == nil, let any = AX.element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) {   // some apps only answer this way
            var owner: pid_t = 0
            AXUIElementGetPid(any, &owner)
            if owner == pid { el = any }
        }
        if let el, AX.isSecure(el) { return .failure(.secure) }
        if IsSecureEventInputEnabled(), el == nil { return .failure(.secure) }
        t.element = el
        let onWeb = el.map(ContextCapture.inWebArea) ?? false
        t.place = place(el, bundle: bundle, onWeb: onWeb)
        t.rect = el.flatMap { selectionRect($0) }
        t.rectIsExact = el != nil && (!onWeb || bundle.hasPrefix("com.apple."))
        t.field = el.flatMap { AXGeom.frame(of: $0) }
        t.window = (AX.element(ax, kAXFocusedWindowAttribute) ?? AX.element(ax, kAXMainWindowAttribute)).flatMap { AXGeom.frame(of: $0) }

        // Native text reports its selection exactly. Web pages can lose line breaks that way, so copy there first.
        let native = !onWeb && ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(el.flatMap(AX.role) ?? "")
        let reported = el.flatMap { AX.string($0, kAXSelectedTextAttribute) } ?? ""
        func styles(_ el: AXUIElement?) -> RichText? {
            guard let el, let r = AX.raw(el, kAXSelectedTextRangeAttribute) else { return nil }
            return RichText.fromAccessibility(el, range: r, plain: t.text)
        }
        if native, !reported.trimmed.isEmpty {
            t.text = reported
            t.how = .accessibility
            t.rich = styles(el)
        } else if let copied = copySelection(pid: pid, wait: onWeb ? 400 : 250) {
            t.text = copied.text
            t.how = .copy
            if t.place != .terminal { t.rich = RichText.fromPasteboard(rtf: copied.rtf, html: copied.html, plain: copied.text) }
        } else if !reported.trimmed.isEmpty {
            t.text = reported
            t.how = .accessibility
            t.rich = styles(el)
        } else if let el, t.place == .editable, !ContextCapture.copiesLineWithoutSelection(pid), selectParagraph(el, into: &t) {
            t.rect = selectionRect(el) ?? t.rect
            t.rich = styles(el)
        } else {
            return .failure(.nothingSelected)
        }
        if t.text.count > EditPrompt.maxChars {
            restoreCaret(t)
            return .failure(.tooLong(t.text.count))
        }
        return .success(t)
    }

    /// For the one-shortcut menu: is the focused element a text field or editor the selection could be replaced in,
    /// and where is the selection? Reads only, copies nothing.
    static func probe(pid: pid_t, selection: String) -> EditTarget? {
        guard AXIsProcessTrusted() else { return nil }
        let app = NSRunningApplication(processIdentifier: pid)
        let bundle = app?.bundleIdentifier ?? ""
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.4)
        guard let el = AX.element(ax, kAXFocusedUIElementAttribute), !AX.isSecure(el) else { return nil }
        var t = EditTarget()
        t.pid = pid
        t.appName = ContextCapture.cleanName(app?.localizedName ?? "")
        t.text = selection
        t.element = el
        let onWeb = ContextCapture.inWebArea(el)
        let role = AX.role(el) ?? ""
        let texty = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(role)
            || (onWeb && (AX.element(el, "AXEditableAncestor") != nil || AX.element(el, "AXHighestEditableAncestor") != nil))
        t.place = texty ? place(el, bundle: bundle, onWeb: onWeb) : .readOnly
        t.rect = selectionRect(el)
        t.rectIsExact = !onWeb || bundle.hasPrefix("com.apple.")
        t.field = AXGeom.frame(of: el)
        t.window = (AX.element(ax, kAXFocusedWindowAttribute) ?? AX.element(ax, kAXMainWindowAttribute)).flatMap { AXGeom.frame(of: $0) }
        return t
    }

    /// Finds the selected text on screen: as the app reports it, else by reading the window's picture (Chromium, Electron).
    static func locate(_ t: EditTarget, near point: CGPoint) async -> CGRect? {
        let window = t.window ?? .infinite
        let reported = t.rect.flatMap { r -> CGRect? in
            let seen = r.intersection(window)
            return seen.isNull || seen.height < 4 ? nil : seen
        }
        if t.rectIsExact, let reported { return reported }
        if let w = t.window, let ocr = await ScreenOCR.read(w) {
            let lines = ocr.placed
            let text = ContextCapture.cleanName(t.text)
            if let f = t.field, f.width > 100, f.height > 14,
               let r = EditPlace.find(text, in: lines.filter { f.insetBy(dx: -4, dy: -4).contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }, near: point) { return r }
            if let r = EditPlace.find(text, in: lines, near: point) { return r }
        }
        if let reported { return reported }
        if let f = t.field, f.width > 0, f.height > 0, f.height <= 160 { return f.intersection(window) }
        return nil
    }

    private static func copySelection(pid: pid_t, wait: Int) -> (text: String, rtf: Data?, html: Data?)? {
        guard let s = Clipboard.captureRich(waitUpTo: wait, trim: false, { SelectionCopier.press(8, pid: pid) }) else { return nil }   // ⌘C
        // With nothing selected, code editors copy the whole line. Pasting over that would add a line instead of replacing one.
        if ContextCapture.copiesLineWithoutSelection(pid), s.text.hasSuffix("\n") { return nil }
        return s
    }

    private static func place(_ el: AXUIElement?, bundle: String, onWeb: Bool) -> EditTarget.Place {
        if terminals.contains(where: { bundle.hasPrefix($0) }) { return .terminal }
        guard let el else { return .editable }
        // VS Code's terminal panel.
        if onWeb, (AX.string(el, kAXDescriptionAttribute) ?? AX.string(el, kAXTitleAttribute) ?? "").hasPrefix("Terminal") { return .terminal }
        if onWeb {
            if ["AXTextArea", "AXTextField", "AXComboBox"].contains(AX.role(el) ?? "") { return .editable }
            if AX.element(el, "AXEditableAncestor") != nil || AX.element(el, "AXHighestEditableAncestor") != nil { return .editable }
            return .readOnly
        }
        if ["AXTextArea", "AXTextField"].contains(AX.role(el) ?? ""), !settable(el, kAXValueAttribute), !settable(el, kAXSelectedTextAttribute) {
            return .readOnly
        }
        return .editable   // can't tell: pasting finds out
    }

    private static func settable(_ el: AXUIElement, _ attr: String) -> Bool {
        var ok = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(el, attr as CFString, &ok) == .success && ok.boolValue
    }

    /// Where the selected text is on screen.
    private static func selectionRect(_ el: AXUIElement) -> CGRect? {
        var r: CGRect?
        if let range = AX.raw(el, kAXSelectedTextRangeAttribute) {
            r = AXGeom.rect(AX.param(el, kAXBoundsForRangeParameterizedAttribute, range))
        }
        if (r?.height ?? 0) < 1, let range = AX.raw(el, "AXSelectedTextMarkerRange") {
            r = AXGeom.rect(AX.param(el, "AXBoundsForTextMarkerRange", range))
        }
        guard let r, r.width >= 1, r.height >= 1 else { return nil }
        return r
    }

    private static func range(_ el: AXUIElement) -> CFRange? {
        guard let v = AX.raw(el, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }

    private static func setRange(_ el: AXUIElement, _ r: CFRange) {
        var r = r
        if let v = AXValueCreate(.cfRange, &r) { AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v) }
    }

    /// Selects the paragraph the caret is in, and checks that it took.
    private static func selectParagraph(_ el: AXUIElement, into t: inout EditTarget) -> Bool {
        guard let value = AX.string(el, kAXValueAttribute), let caret = range(el), caret.length == 0,
              let p = paragraph(in: value, at: caret.location) else { return false }
        setRange(el, p)
        usleep(60_000)
        let want = (value as NSString).substring(with: NSRange(location: p.location, length: p.length))
        guard AX.string(el, kAXSelectedTextAttribute) == want else {
            setRange(el, caret)
            return false
        }
        t.text = want
        t.how = .paragraph(p, caret: caret)
        return true
    }

    /// The paragraph around an index, without its line break.
    static func paragraph(in s: String, at index: Int) -> CFRange? {
        let ns = s as NSString
        guard index >= 0, index <= ns.length else { return nil }
        var start = 0, end = 0
        ns.getParagraphStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: index, length: 0))
        guard end > start, !ns.substring(with: NSRange(location: start, length: end - start)).trimmed.isEmpty else { return nil }
        return CFRange(location: start, length: end - start)
    }

    /// Cancelled: the paragraph we selected goes back to being a caret.
    static func restoreCaret(_ t: EditTarget) {
        if case .paragraph(let p, let caret) = t.how, let el = t.element,
           let now = range(el), now.location == p.location, now.length == p.length { setRange(el, caret) }
    }

    /// The selection is still the text we edited.
    static func stillSelected(_ t: EditTarget) -> Bool {
        switch t.how {
        case .copy:
            return copySelection(pid: t.pid, wait: 500)?.text == t.text
        case .accessibility:
            return t.element.flatMap { AX.string($0, kAXSelectedTextAttribute) } == t.text
        case .paragraph(let p, _):
            guard let el = t.element else { return false }
            if AX.string(el, kAXSelectedTextAttribute) == t.text { return true }
            setRange(el, p)
            usleep(60_000)
            return AX.string(el, kAXSelectedTextAttribute) == t.text
        }
    }

    enum Outcome { case replaced, selectionChanged, appGone, notPasted }

    /// Replaces the selection with ⌘V, so the app's own ⌘Z undoes it. Call with our panel out of the way.
    @MainActor
    static func replace(_ t: EditTarget, with text: String, rich: [NSPasteboard.PasteboardType: Data] = [:]) async -> Outcome {
        guard let app = NSRunningApplication(processIdentifier: t.pid), !app.isTerminated else { return .appGone }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != t.pid {
            app.activate()
            try? await Task.sleep(for: .milliseconds(350))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == t.pid else { return .appGone }
        } else {
            try? await Task.sleep(for: .milliseconds(120))   // the app's window takes the keyboard back
        }
        guard await Task.detached(operation: { stillSelected(t) }).value else { return .selectionChanged }
        let pid = t.pid
        guard await Paster.paste(text, rich: rich, press: { SelectionCopier.press(9, pid: pid) }) else { return .notPasted }   // ⌘V
        // Where the app reports its selection, check that it's no longer the old text.
        if case .copy = t.how { return .replaced }
        return t.element.flatMap { AX.string($0, kAXSelectedTextAttribute) } == t.text && t.text != text ? .notPasted : .replaced
    }
}

/// Puts text on the clipboard just long enough for another app to paste it, then puts back what was there.
final class Paster: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let text: String
    private let rich: [NSPasteboard.PasteboardType: Data]
    private var read = false

    private init(_ text: String, _ rich: [NSPasteboard.PasteboardType: Data]) { self.text = text; self.rich = rich }

    func pasteboard(_ pb: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let d = rich[type] { item.setData(d, forType: type) } else { item.setString(text, forType: type) }
        read = true
    }

    /// False if nothing asked for the text: the paste didn't happen. The clipboard is put back either way.
    @MainActor
    /// `rich`: HTML and RTF of the same text, for apps that keep formatting.
    static func paste(_ text: String, rich: [NSPasteboard.PasteboardType: Data] = [:], on pb: NSPasteboard = .general,
                      press: () -> Void) async -> Bool {
        let p = Paster(text, rich)
        let saved = Clipboard.save(pb)
        pb.prepareForNewContents(with: .currentHostOnly)   // not to the user's other devices
        let item = NSPasteboardItem()
        item.setDataProvider(p, forTypes: [.string] + rich.keys.sorted { $0.rawValue < $1.rawValue })
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))   // clipboard managers: don't keep it
        pb.writeObjects([item])
        let count = pb.changeCount
        press()
        let start = Date()
        while !p.read, Date().timeIntervalSince(start) < 2 { try? await Task.sleep(for: .milliseconds(20)) }
        if p.read { try? await Task.sleep(for: .milliseconds(350)) }   // it may ask more than once
        if pb.changeCount == count { Clipboard.restore(saved, to: pb) }
        return p.read
    }
}

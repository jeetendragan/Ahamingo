import AppKit

/// "Ask Ahamingo" in other apps' right-click menus, for people with a hand on the mouse. It's a macOS Service (NSServices in
/// Info.plist): macOS shows it when text is selected and hands us that text, and it opens the same menu as the shortcut.
/// Where it appears (straight in the menu, or under Services) is up to macOS and the app.
@MainActor
final class RightClick: NSObject {
    private let open: (String) -> Void

    init(open: @escaping (String) -> Void) {
        self.open = open
        super.init()
        NSApp.servicesProvider = self
    }

    /// NSMessage in Info.plist. The other app waits for this to return, so the work starts afterwards.
    @objc func askAhamingo(_ pboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = Self.text(from: pboard) else {
            error.pointee = "Select some text first."
            return
        }
        lensLog.notice("right-click: \(text.count) chars")
        DispatchQueue.main.async { [open] in open(text) }
    }

    /// Puts the app the text is in back in front, so its selection can be read and edited, and our menu doesn't close as it returns.
    static func giveBack(_ app: NSRunningApplication) async {
        NSApp.yieldActivation(to: app)
        app.activate(from: .current)
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            try? await Task.sleep(for: .milliseconds(25))
        }
        try? await Task.sleep(for: .milliseconds(60))   // its own notice that it's in front arrives a moment later
    }

    static func text(from pboard: NSPasteboard) -> String? {
        guard let t = pboard.string(forType: .string)?.trimmed, !t.isEmpty else { return nil }
        return t
    }

    /// Where to read around: the pointer if it's still on the selection, else the middle of the selection.
    nonisolated static func readingPoint(pointer: CGPoint, selection: CGRect?) -> CGPoint {
        guard let r = selection, !r.isEmpty, !r.contains(pointer) else { return pointer }
        return CGPoint(x: r.midX, y: r.midY)
    }

    /// The selection wasn't found on screen, so whatever is under the pointer is only what the right-click menu covered.
    nonisolated static func forgetPointer(_ ctx: inout CapturedContext) {
        ctx.hoveredWord = nil
        ctx.hoveredSentence = nil
        ctx.elementText = nil
        ctx.linkURL = nil
        ctx.wordSource = ""
    }
}

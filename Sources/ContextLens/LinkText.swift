import AppKit
import SwiftUI

/// Card text a little softer than the label colour, light or dark to match where it's drawn. Not
/// `labelColor.withAlphaComponent`: that settles on black or white when it's called, by whatever appearance is current
/// then, which drew white text on light cards. Made once each, so an unchanged line compares equal and isn't redrawn.
extension NSColor {
    static let cardText88 = cardText(0.88)
    static let cardText90 = cardText(0.90)
    static let cardText92 = cardText(0.92)

    private static func cardText(_ opacity: CGFloat) -> NSColor {
        NSColor(name: nil) { look in
            var c = NSColor.labelColor
            look.performAsCurrentDrawingAppearance { c = NSColor.labelColor.withAlphaComponent(opacity) }
            return c
        }
    }
}

/// A line of card text with source links in it. SwiftUI's Text can't tell which link the pointer is over, so lines
/// with links are drawn by a small NSTextView: the link under the pointer opens its page preview after the hover delay
/// (when hover previews are on), a click opens it at once, and ⌘-click opens it in the browser.
struct LinkText: NSViewRepresentable {
    let markdown: String
    var size: CGFloat
    var weight: NSFont.Weight = .regular
    var italic = false
    var color: NSColor = .labelColor
    var linkColor: NSColor
    var lineSpacing: CGFloat = 0
    var open: (URL) -> Void
    /// Told the linked words and their sentence just before a link opens, so the page can scroll to them.
    var picked: (URL, String, String) -> Void = { _, _, _ in }

    /// Where the first line's baseline sits, from the top.
    static func baseline(size: CGFloat) -> CGFloat {
        NSLayoutManager().defaultBaselineOffset(for: NSFont.systemFont(ofSize: size))
    }

    func makeNSView(context: Context) -> LinkTextView {
        let v = LinkTextView(frame: .zero)
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.isRichText = true
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = true
        v.isVerticallyResizable = false
        v.isHorizontallyResizable = false
        v.delegate = v
        v.setAccessibilityRole(.staticText)
        update(v, scheme: context.environment.colorScheme)
        return v
    }

    func updateNSView(_ v: LinkTextView, context: Context) { update(v, scheme: context.environment.colorScheme) }

    private func update(_ v: LinkTextView, scheme: ColorScheme) {
        // The text view takes its light or dark look from the card's SwiftUI side, not from whatever AppKit passes
        // down: they disagreed once, which drew linked lines in white on a light card.
        let look = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        if v.appearance?.name != look?.name { v.appearance = look; v.needsDisplay = true }
        v.open = open
        v.picked = picked
        v.linkTextAttributes = [
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: linkColor.withAlphaComponent(0.35),
            .cursor: NSCursor.pointingHand,
        ]
        let text = attributed()
        if v.textStorage?.isEqual(to: text) != true { v.textStorage?.setAttributedString(text) }
        v.fitContainer()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: LinkTextView, context: Context) -> CGSize? {
        // Measured on a copy: setting the view's own container to a size SwiftUI only asked about (it also asks
        // about the widest the text could be) left it at that width, so the text ran off the card.
        guard let text = v.textStorage, text.length > 0 else { return CGSize(width: proposal.width ?? 0, height: 0) }
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: width ?? ceil(used.width), height: ceil(used.height))
    }

    /// The line's inline Markdown (bold, italics, code, links) as attributed text in the card's fonts.
    private func attributed() -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        let out = NSMutableAttributedString()
        guard let a = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSAttributedString(string: markdown, attributes: [.font: font(bold: false, italic: italic, code: false),
                                                                     .foregroundColor: color, .paragraphStyle: para])
        }
        for run in a.runs {
            let intent = run.inlinePresentationIntent ?? []
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font(bold: intent.contains(.stronglyEmphasized), italic: italic || intent.contains(.emphasized),
                            code: intent.contains(.code)),
                .foregroundColor: color,
                .paragraphStyle: para,
            ]
            if let url = run.link { attrs[.link] = url }
            out.append(NSAttributedString(string: String(a[run.range].characters), attributes: attrs))
        }
        return out
    }

    private func font(bold: Bool, italic: Bool, code: Bool) -> NSFont {
        var f = code ? NSFont.monospacedSystemFont(ofSize: size * 0.95, weight: bold ? .bold : weight)
                     : NSFont.systemFont(ofSize: size, weight: bold ? .bold : weight)
        if italic { f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(.italic), size: f.pointSize) ?? f }
        return f
    }
}

final class LinkTextView: NSTextView, NSTextViewDelegate {
    var open: (URL) -> Void = { _ in }
    var picked: (URL, String, String) -> Void = { _, _, _ in }
    private var hovered: URL?
    private var hoveredAt = 0

    /// Passes on the words of the link at `index` and the sentence around them, then opens it.
    private func open(_ url: URL, at index: Int) {
        if let storage = textStorage, index < storage.length {
            var range = NSRange()
            _ = storage.attribute(.link, at: index, effectiveRange: &range)
            let label = (storage.string as NSString).substring(with: range)
            picked(url, label, PageFocus.sentence(in: storage.string, around: range))
        }
        open(url)
    }
    private var pending: DispatchWorkItem?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The text wraps at the view's own width, whatever sizes SwiftUI measured it at.
    func fitContainer() {
        guard let c = textContainer, bounds.width > 0, c.containerSize.width != bounds.width else { return }
        c.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitContainer()
    }

    override func layout() {
        super.layout()
        fitContainer()
    }

    /// So the line sits on the same baseline as the label beside it (fact rows, bullets).
    override var firstBaselineOffsetFromTop: CGFloat {
        guard let layout = layoutManager, let storage = textStorage, storage.length > 0,
              let font = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return super.firstBaselineOffsetFromTop }
        let line = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        return textContainerOrigin.y + line.minY + layout.defaultBaselineOffset(for: font)
    }
    override var lastBaselineOffsetFromBottom: CGFloat {
        guard let storage = textStorage, storage.length > 0,
              let font = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return super.lastBaselineOffsetFromBottom }
        return -font.descender
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas where t.owner === self && t.userInfo?["links"] != nil { removeTrackingArea(t) }
        // Our cards never take focus from the app being read, so track the pointer even while another app is active.
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: ["links": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let url = link(at: point)
        if url != nil { NSCursor.pointingHand.set() } else { super.mouseMoved(with: event) }
        guard url != hovered else { return }
        hovered = url
        if url != nil, let i = characterIndex(at: point) { hoveredAt = i }
        pending?.cancel()
        pending = nil
        guard let url, AppSettings.shared.hoverPreviews else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.hovered == url else { return }
            self.open(url, at: self.hoveredAt)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + AppSettings.shared.hoverDelay, execute: work)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hovered = nil
        pending?.cancel()
        pending = nil
    }

    /// The character drawn at a point in the view.
    private func characterIndex(at point: NSPoint) -> Int? {
        guard let layout = layoutManager, let container = textContainer else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        return layout.characterIndexForGlyph(at: layout.glyphIndex(for: p, in: container))
    }

    /// The link drawn at a point in the view, if any.
    func link(at point: NSPoint) -> URL? {
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: p, in: container)
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard rect.insetBy(dx: -1, dy: -1).contains(p) else { return nil }
        let i = layout.characterIndexForGlyph(at: glyph)
        guard i < storage.length else { return nil }
        switch storage.attribute(.link, at: i, effectiveRange: nil) {
        case let u as URL: return u
        case let s as String: return URL(string: s)
        default: return nil
        }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }
        pending?.cancel()
        if NSEvent.modifierFlags.contains(.command) {
            NSWorkspace.shared.open(url)
        } else {
            open(url, at: charIndex)
        }
        return true
    }
}

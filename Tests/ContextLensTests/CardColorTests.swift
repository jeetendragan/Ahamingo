import AppKit
import SwiftUI
import Testing
@testable import ContextLens

/// Card text must be dark on a light card and light on a dark one, whatever appearance was current when it was built.
@MainActor
@Suite(.serialized) struct CardColorTests {
    static let link = "https://en.wikipedia.org/wiki/Attention"
    /// Linked text in every kind of line: type line, paragraph, fact row, bullet, note, callout.
    static let markdown = """
        # Attention
        _Concept · [Focus](\(link)) over time_
        A paragraph with a [linked phrase](\(link)) in the middle of it.
        - **Origin:** A fact row with a [linked phrase](\(link)) in it
        - A bullet with a [linked phrase](\(link)) in it
        _Did you mean: a note with a [linked phrase](\(link))?_
        **In this context:** A callout with a [linked phrase](\(link)) in it.
        """

    func linkViews(in v: NSView) -> [LinkTextView] {
        (v as? LinkTextView).map { [$0] } ?? v.subviews.flatMap(linkViews)
    }

    /// 0 (black) to 1 (white), as drawn in `appearance`.
    func brightness(_ color: NSColor, in appearance: NSAppearance) -> CGFloat {
        var b: CGFloat = 0
        appearance.performAsCurrentDrawingAppearance {
            if let c = color.usingColorSpace(.sRGB) { b = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent }
        }
        return b
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [NSAppearance.Name.aqua, .darkAqua])
    func linkedTextIsReadable(shown: NSAppearance.Name, builtIn: NSAppearance.Name) {
        _ = NSApplication.shared
        GlassBackground.withinWindow = true
        let look = NSAppearance(named: shown)!
        let vm = LensViewModel()
        vm.contextSummary = "Test · “card”"
        let panel = makeCardPanel(size: NSSize(width: 420, height: 620), glass: true)
        panel.appearance = look
        defer { panel.close() }
        let host = NSHostingView(rootView: LensView(vm: vm, onClose: {}))
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        // AppKit's current appearance isn't always the card's when SwiftUI builds the text. A colour worked out then
        // (`labelColor.withAlphaComponent`) kept the wrong look: white text on a light card.
        NSAppearance(named: builtIn)!.performAsCurrentDrawingAppearance {
            vm.turns = [Turn(markdown: Self.markdown)]
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        }
        host.layoutSubtreeIfNeeded()

        let views = linkViews(in: host)
        #expect(views.count == 6)
        for v in views {
            guard let st = v.textStorage else { continue }
            st.enumerateAttributes(in: NSRange(location: 0, length: st.length)) { attrs, r, _ in
                guard attrs[.link] == nil, let c = attrs[.foregroundColor] as? NSColor else { return }
                let b = brightness(c, in: look)
                let text = st.attributedSubstring(from: r).string.prefix(24)
                #expect(shown == .aqua ? b < 0.5 : b > 0.5, "'\(text)' has brightness \(b) on a \(shown == .aqua ? "light" : "dark") card")
            }
        }
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../build.noindex/test-renders").standardized
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            let name = "colors-\(shown == .aqua ? "light" : "dark")-built-\(builtIn == .aqua ? "light" : "dark").png"
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
        }
    }
}

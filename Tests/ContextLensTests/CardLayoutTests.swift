import AppKit
import SwiftUI
import Testing
@testable import ContextLens

/// Lays real cards out offscreen at several widths and checks that linked text wraps inside the card.
/// Each card is also written to build.noindex/test-renders/ as a PNG, for a look by eye.
@MainActor
@Suite(.serialized) struct CardLayoutTests {
    nonisolated static let wiki = "https://en.wikipedia.org/wiki/Joint_embedding"
    nonisolated static let arxiv = "https://arxiv.org/abs/2511.00001"

    /// Kinds of card text: links in every section, long words, very long lines, a follow-up answer.
    nonisolated(unsafe) static let cards: [(name: String, turns: [Turn])] = [
        ("context-links", [Turn(markdown: """
            # JEPA
            _Concept · Joint Embedding Predictive Architecture_
            A self-supervised method that predicts representations instead of pixels.
            - **Purpose:** Learns world models by predicting embeddings from context.
            **In this context:** [Joint Embedding Predictive Architecture](\(wiki)) and [INTACT/SADL](\(arxiv)) are why the post says training no longer has to degrade or collapse, as highlighted in the thread.
            """)]),
        ("links-everywhere", [Turn(markdown: """
            # While We Watched
            _Film · [Documentary](\(wiki)) about Indian TV news_
            Streams on [PBS.org](\(arxiv)) and airs on [PBS SoCal](\(wiki)), PBS Wisconsin and [VPM](\(arxiv)) across the United States this season.
            - **Premiere:** [September 4, 2023](\(wiki)) on POV, the long-running independent documentary series on public television
            - Mentioned in a [bullet without a label](\(arxiv)) that is long enough to wrap onto a second line
            _Did you mean: [the 2022 festival cut](\(wiki))?_
            **In this context:** [Short](\(wiki)).
            """)]),
        ("long-word", [Turn(markdown: """
            # Address
            _Link · A long address_
            Visit [pbs.org/pov/films/whilewewatched/extra/really/long/path/that/never/breaks](\(arxiv)) to watch.
            **In this context:** [Supercalifragilisticexpialidociousandsomemorelettersthatkeepgoing](\(wiki)) is one long word.
            """)]),
        ("follow-up", [
            Turn(markdown: "# Mercury\n_Company · Banking for startups_\nOnline banking."),
            Turn(question: "where can I read more?", markdown: "Read the [Mercury review on Wallet Grower](\(arxiv)) or the [company's own help pages](\(wiki)), which cover fees, wires and limits in detail."),
        ]),
    ]

    nonisolated static let widths: [CGFloat] = [340, 420, 640]

    /// A card in a real card panel, as the app makes it: the hosting view sizes itself, which is when SwiftUI
    /// measures the text at sizes other than the one it's drawn at.
    func panel(width: CGFloat) -> (LensViewModel, NSHostingView<LensView>, LensPanel) {
        _ = NSApplication.shared
        GlassBackground.withinWindow = true
        let vm = LensViewModel()
        vm.contextSummary = "Test · “card”"
        let panel = makeCardPanel(size: NSSize(width: width, height: 700), glass: true)
        let host = NSHostingView(rootView: LensView(vm: vm, onClose: {}))
        panel.contentView = host
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))   // never on screen
        panel.orderFrontRegardless()
        return (vm, host, panel)
    }

    func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))   // let the card's animations finish
        host.layoutSubtreeIfNeeded()
    }

    /// A card whose text streams in a word at a time, as answers do, laid out after each word.
    /// `settleAtEnd`: the words stream without links and the links come at the end, as the fallback adds them.
    func streamed(_ turns: [Turn], width: CGFloat, settleAtEnd: Bool = false) -> (NSHostingView<LensView>, LensPanel) {
        let (vm, host, panel) = panel(width: width)
        vm.isWorking = true
        var shown: [Turn] = []
        for t in turns {
            shown.append(Turn(question: t.question, markdown: ""))
            var text = ""
            for word in (settleAtEnd ? SourceLinks.plain(t.markdown) : t.markdown).split(separator: " ", omittingEmptySubsequences: false) {
                text += (text.isEmpty ? "" : " ") + word
                shown[shown.count - 1].markdown = text
                vm.turns = shown
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            }
        }
        if settleAtEnd { vm.turns = turns }
        vm.isWorking = false
        settle(host)
        return (host, panel)
    }

    /// A card shown whole, after its panel was resized wider and back, as when the user resizes it.
    func layout(_ turns: [Turn], width: CGFloat) -> (NSHostingView<LensView>, LensPanel) {
        let (vm, host, panel) = panel(width: width)
        vm.turns = turns
        for w in [width + 300, width] {
            panel.setContentSize(NSSize(width: w, height: 700))
            settle(host)
        }
        return (host, panel)
    }

    func linkViews(in v: NSView) -> [LinkTextView] {
        (v as? LinkTextView).map { [$0] } ?? v.subviews.flatMap(linkViews)
    }

    func save(_ host: NSView, _ name: String) {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../build.noindex/test-renders").standardized
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// How the text arrives: all at once, streamed with its links, or streamed plain with the links added at the end.
    enum Arrival: CaseIterable, Sendable { case whole, streamed, linkedAtEnd }

    func arrive(_ turns: [Turn], width: CGFloat, _ how: Arrival) -> (NSHostingView<LensView>, LensPanel) {
        switch how {
        case .whole: layout(turns, width: width)
        case .streamed: streamed(turns, width: width)
        case .linkedAtEnd: streamed(turns, width: width, settleAtEnd: true)
        }
    }

    @Test(arguments: cards.indices, Arrival.allCases)
    func linkedTextWrapsInsideTheCard(card: Int, arrival: Arrival) {
        for width in Self.widths { check(card: card, width: width, arrival: arrival) }
    }

    func check(card: Int, width: CGFloat, arrival: Arrival) {
        let (name, turns) = Self.cards[card]
        let (host, window) = arrive(turns, width: width, arrival)
        defer { window.close() }
        let views = linkViews(in: host)
        #expect(!views.isEmpty, "\(name): no linked lines were drawn")
        for v in views {
            guard let lm = v.layoutManager, let tc = v.textContainer else { continue }
            let text = v.string.prefix(40)
            let used = lm.usedRect(for: tc)
            let frame = v.convert(v.bounds, to: host)
            // Wraps at its own width…
            #expect(abs(tc.containerSize.width - v.bounds.width) < 0.5, "\(name) @\(Int(width)): '\(text)' wraps at \(Int(tc.containerSize.width)), view is \(Int(v.bounds.width))")
            #expect(used.width <= v.bounds.width + 1, "\(name) @\(Int(width)): '\(text)' is \(Int(used.width)) wide in a \(Int(v.bounds.width)) view")
            // …is tall enough to show every line…
            #expect(used.height <= v.bounds.height + 1, "\(name) @\(Int(width)): '\(text)' is cut off at the bottom")
            // …and stays inside the card, clear of its 18pt margins.
            #expect(frame.minX >= 0 && frame.maxX <= width - 17, "\(name) @\(Int(width)): '\(text)' spans \(Int(frame.minX))–\(Int(frame.maxX)) of \(Int(width))")
        }
        save(host, "\(name)-\(Int(width))-\(arrival)")
    }

    /// The bug from the "In this context" callout: the text ran on one line past the card's edge.
    @Test(arguments: Arrival.allCases) func contextCalloutWrapsOverSeveralLines(arrival: Arrival) {
        let (host, window) = arrive(Self.cards[0].turns, width: 420, arrival)
        defer { window.close() }
        let callout = linkViews(in: host).first { $0.string.hasPrefix("Joint Embedding") }
        #expect(callout != nil)
        if let v = callout, let lm = v.layoutManager, let tc = v.textContainer {
            let lineHeight = lm.defaultLineHeight(for: NSFont.systemFont(ofSize: 12.5))
            #expect(lm.usedRect(for: tc).height > lineHeight * 1.5, "the callout should wrap onto more than one line at 420pt")
        }
    }

    /// Where a link is drawn, the view finds it; elsewhere it finds none (that's what hover uses).
    @Test func hoverFindsTheLinkUnderThePointer() {
        let (host, window) = layout(Self.cards[1].turns, width: 420)
        defer { window.close() }
        var checked = 0
        for v in linkViews(in: host) {
            guard let lm = v.layoutManager, let tc = v.textContainer, let st = v.textStorage else { continue }
            st.enumerateAttribute(.link, in: NSRange(location: 0, length: st.length)) { value, range, _ in
                guard let value else { return }
                let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
                let r = lm.boundingRect(forGlyphRange: glyphs, in: tc)
                let p = NSPoint(x: r.midX + v.textContainerOrigin.x, y: r.midY + v.textContainerOrigin.y)
                #expect(v.link(at: p)?.absoluteString == (value as? URL)?.absoluteString)
                checked += 1
            }
            #expect(v.link(at: NSPoint(x: v.bounds.maxX - 1, y: v.bounds.maxY + 40)) == nil)
        }
        #expect(checked >= 5)
    }
}

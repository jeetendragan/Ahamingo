import AppKit
import SwiftUI
import Testing
@testable import ContextLens

/// The suggested questions come after the answer and take some of its room: the end of a follow-up's answer stays in view.
@MainActor @Suite(.serialized) struct FollowScrollTests {
    private final class Model: ObservableObject {
        @Published var working = true
        @Published var chips = false
        @Published var turns = 2
        @Published var lines = 60
    }
    private struct Page: View {
        @ObservedObject var m: Model
        var body: some View {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading) { ForEach(0..<m.lines, id: \.self) { Text("Line \($0)") } }
                        .background(FollowScroll(active: m.working, run: m.turns))
                }
                if m.chips { Color.gray.frame(height: 80) }
            }
        }
    }

    private func gap(turns: Int, scrollUp: Bool = false) async -> CGFloat {
        let m = Model()
        m.turns = turns
        m.working = turns > 1
        let host = NSHostingView(rootView: Page(m: m))
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = host
        func settle(_ ms: Int) async { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(ms)); host.layoutSubtreeIfNeeded() }
        await settle(200)
        m.lines += 5
        await settle(200)
        m.working = false
        await settle(800)
        func find(_ v: NSView) -> NSScrollView? { v as? NSScrollView ?? v.subviews.lazy.compactMap(find).first }
        guard let s = find(host), let doc = s.documentView else { return -1 }
        if scrollUp { s.contentView.scroll(to: NSPoint(x: 0, y: 100)); s.reflectScrolledClipView(s.contentView) }
        m.chips = true
        await settle(400)
        return doc.frame.height - s.contentView.bounds.maxY
    }

    @Test func theEndStaysInView() async { #expect(abs(await gap(turns: 2)) < 2) }
    @Test func notAfterScrollingUp() async { #expect(await gap(turns: 2, scrollUp: true) > 200) }
    @Test func theFirstAnswerIsReadFromTheTop() async { #expect(await gap(turns: 1) > 200) }
}

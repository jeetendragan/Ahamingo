import AppKit
import SwiftUI
import Testing
import WebKit
@testable import ContextLens

/// The page preview's full screen and copy-address buttons. Never loads a real page or touches the login keychain.
@MainActor
@Suite(.serialized) struct WebPreviewTests {
    func preview() -> WebCard {
        _ = NSApplication.shared
        let web = WebCard(url: URL(string: "about:blank")!, title: "Example", owner: nil,
                          size: NSSize(width: 560, height: 680), dataStore: .nonPersistent(), onClose: { _ in })
        web.panel.setFrameOrigin(NSPoint(x: 200, y: 200))
        return web
    }

    @Test func fullScreenCoversTheScreenAndComesBack() {
        let web = preview()
        defer { web.panel.close() }
        let before = web.panel.frame
        web.toggleFullScreen()
        let screen = (web.panel.screen ?? NSScreen.main)!.frame
        #expect(web.isFullScreen)
        #expect(web.pinned, "a full-screen preview shouldn't be replaced by the next lookup")
        #expect(web.panel.frame == screen)
        #expect(web.panel.level.rawValue > NSWindow.Level.floating.rawValue)
        web.toggleFullScreen()
        #expect(!web.isFullScreen)
        #expect(web.panel.frame == before)
        #expect(web.panel.level == .floating)
    }

    @Test func copiesThePageAddress() {
        let web = preview()
        defer { web.panel.close() }
        // Put the user's clipboard back afterwards.
        let board = NSPasteboard.general
        let saved = board.pasteboardItems?.map { item in
            item.types.reduce(into: [NSPasteboard.PasteboardType: Data]()) { $0[$1] = item.data(forType: $1) }
        } ?? []
        defer {
            board.clearContents()
            board.writeObjects(saved.map { d in
                let item = NSPasteboardItem()
                for (t, v) in d { item.setData(v, forType: t) }
                return item
            })
        }
        web.copyURL()
        #expect(board.string(forType: .string) == web.currentURL.absoluteString)
    }

    func webView(in v: NSView) -> WKWebView? {
        (v as? WKWebView) ?? v.subviews.lazy.compactMap(webView).first
    }

    func wait(until done: () -> Bool, timeout: TimeInterval = 5) {
        let end = Date().addingTimeInterval(timeout)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// The header is one slim row at the very top: the page starts right under it, with no empty title-bar strip above.
    @Test func headerIsSlimAndAtTheTop() {
        let web = preview()
        defer { web.panel.close() }
        let host = web.panel.contentView!
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard let page = webView(in: host) else { Issue.record("no web view"); return }
        let frame = page.convert(page.bounds, to: nil)          // window coordinates, bottom-left origin
        let gap = web.panel.contentLayoutRect.union(web.panel.frame.size == .zero ? .zero : NSRect(origin: .zero, size: web.panel.frame.size)).maxY - frame.maxY
        #expect(gap <= WebPreviewView.headerHeight + 2, "the page starts \(gap)pt below the top")
    }

    /// Back and forward follow the page's history and move through it.
    @Test func backAndForward() {
        let web = preview()
        defer { web.panel.close() }
        web.panel.contentView!.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard let page = webView(in: web.panel.contentView!) else { Issue.record("no web view"); return }
        wait { !page.isLoading }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("accha-nav-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["One", "Two"] {
            try? "<title>\(name)</title><p>\(name)</p>".write(to: dir.appendingPathComponent("\(name).html"), atomically: true, encoding: .utf8)
        }
        page.loadFileURL(dir.appendingPathComponent("One.html"), allowingReadAccessTo: dir)
        wait { !page.isLoading && page.title == "One" }
        // The command-line test runner has no WebContent process on some Macs, so pages never load there:
        // then only the starting state is checked.
        guard page.title == "One" else {
            #expect(!web.state.canGoBack && !web.state.canGoForward)
            return
        }
        page.loadFileURL(dir.appendingPathComponent("Two.html"), allowingReadAccessTo: dir)
        wait { !page.isLoading && page.title == "Two" }
        #expect(page.canGoBack)
        wait { web.state.canGoBack }
        #expect(web.state.canGoBack, "the back button follows the page's history")
        web.goBack()
        wait { page.title == "One" }
        #expect(page.title == "One")
        #expect(page.canGoForward)
        web.goForward()
        wait { page.title == "Two" }
        #expect(page.title == "Two")
    }

    /// Draws the header with its buttons to build.noindex/test-renders/ for a look by eye.
    @Test func headerShowsTheButtons() {
        let web = preview()
        defer { web.panel.close() }
        let host = web.panel.contentView!
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../build.noindex/test-renders").standardized
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let top = NSRect(x: 0, y: host.isFlipped ? 0 : host.bounds.height - 80, width: host.bounds.width, height: 80)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: top) else { return }
        host.cacheDisplay(in: top, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("preview-header.png"))
        #expect(rep.pixelsWide > 0)
    }
}

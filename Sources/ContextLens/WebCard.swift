import AppKit
import SwiftUI
import WebKit

/// A source page shown in a floating panel next to its card.
@MainActor
final class WebCard: NSObject, StackCard, WKNavigationDelegate {
    let panel: LensPanel
    let url: URL
    weak var owner: LensCard?
    var pinned = false
    /// Opened from a chat in the app's main window.
    var fromWindow = false
    var originPID: pid_t?
    var source: SourceKey?
    private let webView: WKWebView
    /// Says no to the page's cookies (CookiePopups.swift); nil if its files are missing.
    let cookies: CookiePopups?
    let state = WebState()
    private var watchers: [NSKeyValueObservation] = []
    /// The passage to scroll to and highlight once the first page has loaded; nil once that's been tried.
    private(set) var focus: PageFocus?
    /// What the search found: "quote 0.93", "words …", "similar …" or "none" (logged, and read by tests).
    private(set) var focusResult: String?

    /// `dataStore`: tests pass a non-persistent one, so they never touch the login keychain.
    init(url: URL, title: String, owner: LensCard?, size: NSSize, dataStore: WKWebsiteDataStore = .default(),
         focus: PageFocus? = nil, onClose: @escaping (StackCard) -> Void) {
        self.url = url
        self.focus = focus
        self.owner = owner
        panel = makeCardPanel(size: size)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        cookies = CookiePopups(config: config)
        webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true   // pinch
        state.zoom = Zoom.saved("pageZoom")
        webView.pageZoom = state.zoom
        state.title = title
        state.host = (url.host ?? url.absoluteString).replacingOccurrences(of: "www.", with: "")
        super.init()
        webView.navigationDelegate = self
        cookies?.attach(webView)
        cookies?.onOutcome = { [weak self] in
            // Hidden and refused can both be reported; refused says more.
            if $0 == .refused || ($0 == .hidden && self?.state.cookies == nil) { self?.state.cookies = $0 }
        }
        // Back/forward and the header follow the page, also for in-page navigation that never finishes a load.
        watchers = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.state.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.state.canGoForward = w.canGoForward } },
            webView.observe(\.title, options: [.new]) { [weak self] w, _ in
                MainActor.assumeIsolated { if let t = w.title, !t.isEmpty { self?.state.title = t } } },
            webView.observe(\.url, options: [.new]) { [weak self] w, _ in
                MainActor.assumeIsolated { if let h = w.url?.host { self?.state.host = h.replacingOccurrences(of: "www.", with: "") } } },
        ]
        panel.contentView = NSHostingView(rootView: WebPreviewView(
            state: state, webView: webView,
            onClose: { [weak self] in if let self { onClose(self) } },
            onDrag: { [weak self] in self?.pinned = true },
            onZoom: { [weak self] in self?.zoom($0) },
            onOpenInBrowser: { [weak self] in
                if let u = self?.webView.url ?? self?.url { NSWorkspace.shared.open(u) }
            },
            onCopyURL: { [weak self] in self?.copyURL() },
            onFullScreen: { [weak self] in self?.toggleFullScreen() }))
        webView.load(URLRequest(url: url))
    }

    func stop() { webView.stopLoading() }

    /// A picture of the page as shown (for `--focus-test`).
    func snapshot() async -> NSImage? { try? await webView.takeSnapshot(configuration: nil) }

    /// Runs a script in the page's own world (for `--cookie-test`).
    func run(_ script: String) async -> Any? { try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) }

    /// Scrolls the page to the passage the answer came from and highlights it (PageFocus.script). Once per preview;
    /// the script itself keeps looking for a few seconds while the page builds itself.
    private func runFocus() {
        guard let focus else { return }
        self.focus = nil
        webView.callAsyncJavaScript("return " + focus.script, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
            let r = (try? result.get()) as? String ?? "failed"
            self?.focusResult = r
            let how = r.components(separatedBy: "|").first ?? r   // not the page's words
            lensLog.notice("preview focus: \(how, privacy: .public)")
        }
    }

    func goBack() { if webView.canGoBack { webView.goBack() } }
    func goForward() { if webView.canGoForward { webView.goForward() } }

    /// The page's current address (after any links clicked inside it).
    var currentURL: URL { webView.url ?? url }

    func copyURL() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(currentURL.absoluteString, forType: .string)
        state.copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.state.copied = false }
    }

    /// The frame to go back to when leaving full screen; nil while the preview isn't full screen.
    private var windowedFrame: NSRect?
    var isFullScreen: Bool { windowedFrame != nil }

    /// Fills the whole screen the preview is on, over the menu bar and Dock, and back. A floating panel that never
    /// activates the app can't take a full-screen Space of its own, so it grows to cover the screen instead.
    func toggleFullScreen() {
        if let back = windowedFrame {
            windowedFrame = nil
            panel.coversScreen = false
            panel.level = .floating
            panel.setFrame(back, display: true, animate: true)
        } else {
            guard let screen = panel.screen ?? NSScreen.main else { return }
            windowedFrame = panel.frame
            panel.coversScreen = true
            pinned = true                        // a new lookup shouldn't replace it
            panel.level = .mainMenu + 1          // above the menu bar and Dock
            panel.setFrame(screen.frame, display: true, animate: true)
            panel.makeKeyAndOrderFront(nil)      // so Esc and the shortcut reach it
        }
        state.fullScreen = isFullScreen
    }

    func zoom(_ step: Zoom.Step) {
        if step == .reset { webView.magnification = 1 }   // undo a pinch too
        state.zoom = Zoom.after(state.zoom, step)
        webView.pageZoom = state.zoom
        UserDefaults.standard.set(state.zoom, forKey: "pageZoom")
    }

    /// What's under a screen point in this page, read with JavaScript (our own web view, so no AX needed):
    /// selection, word, its paragraph, an enclosing link, plus the page title, URL and text.
    /// Returns nil when the page can't be scripted (e.g. a PDF).
    func inspect(at screenPoint: NSPoint) async -> CapturedContext? {
        let inWindow = panel.convertPoint(fromScreen: screenPoint)
        var p = webView.convert(inWindow, from: nil)          // WKWebView is flipped: top-left origin
        let scale = webView.pageZoom * webView.magnification
        p = CGPoint(x: p.x / scale, y: p.y / scale)           // points → the zoomed page's CSS px
        let js = """
        (function(x, y) {
          if (window.visualViewport) { x += visualViewport.offsetLeft; y += visualViewport.offsetTop; }
          const sel = String(window.getSelection() || '').trim();
          let word = '', block = '', href = '';
          const el = document.elementFromPoint(x, y);
          const a = el && el.closest ? el.closest('a[href]') : null;
          if (a) href = a.href;
          const r = document.caretRangeFromPoint ? document.caretRangeFromPoint(x, y) : null;
          if (r && r.startContainer && r.startContainer.nodeType === 3) {
            const t = r.startContainer.textContent; let s = r.startOffset, e = r.startOffset;
            const w = c => /[\\p{L}\\p{N}_'’.\\-]/u.test(c);
            while (s > 0 && w(t[s - 1])) s--;
            while (e < t.length && w(t[e])) e++;
            word = t.slice(s, e).replace(/^[.'’\\-]+|[.'’\\-]+$/g, '');
            const host = r.startContainer.parentElement;
            const b = host && host.closest ? (host.closest('p,li,td,th,dd,blockquote,h1,h2,h3,h4,h5,h6') || host) : null;
            block = b ? (b.innerText || t) : t;
          } else if (el) {
            block = (el.innerText || '').slice(0, 1500);
          }
          return JSON.stringify({ sel, word, block: block.slice(0, 2000), href,
                                  title: document.title, url: location.href,
                                  page: ((document.body && document.body.innerText) || '').slice(0, 4000) });
        })(\(p.x), \(p.y))
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }

        var ctx = CapturedContext()
        ctx.appName = "Ahamingo preview"
        ctx.windowTitle = o["title"]
        ctx.url = o["url"]
        func nonEmpty(_ k: String) -> String? { o[k].flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed } }
        if let s = nonEmpty("sel") { ctx.selection = String(s.prefix(2000)) }
        if let w = nonEmpty("word") { ctx.hoveredWord = w }
        if let b = nonEmpty("block") {
            ctx.elementText = String(b.prefix(1500))
            if let w = ctx.hoveredWord {
                let r = (b as NSString).range(of: w)
                ctx.hoveredSentence = TextUtil.sentence(in: b, at: r.location == NSNotFound ? 0 : r.location)
            }
        }
        if let pg = nonEmpty("page") { ctx.pageText = pg }
        if let h = nonEmpty("href"), let u = URL(string: h), let sc = u.scheme?.lowercased(), sc == "http" || sc == "https" {
            ctx.linkURL = u
        }
        // A PDF or blank page gives nothing useful: let the caller fall back.
        guard ctx.selection != nil || ctx.hoveredWord != nil || ctx.linkURL != nil else { return nil }
        return ctx
    }

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        Task { @MainActor in
            self.state.loading = true
            self.state.cookies = nil
        }
    }
    nonisolated func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // Pages that keep loading (ads, trackers) finish late: look a little after the page arrives instead of waiting.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            self.runFocus()
        }
    }
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.runFocus()
            self.state.loading = false
            if let t = webView.title, !t.isEmpty { self.state.title = t }
            if let h = webView.url?.host { self.state.host = h.replacingOccurrences(of: "www.", with: "") }
        }
    }
    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.state.loading = false }
    }
    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.state.loading = false
            self.state.error = error.localizedDescription
        }
    }
}

@MainActor
final class WebState: ObservableObject {
    @Published var title = ""
    @Published var host = ""
    @Published var loading = true
    @Published var error: String?
    @Published var zoom = 1.0
    @Published var copied = false
    @Published var fullScreen = false
    /// How this page's cookie pop-up was answered; nil when it had none.
    @Published var cookies: CookiePopups.Outcome?
    @Published var canGoBack = false
    @Published var canGoForward = false
}

struct WebPreviewView: View {
    @ObservedObject var state: WebState
    let webView: WKWebView
    var onClose: () -> Void
    var onDrag: () -> Void
    var onZoom: (Zoom.Step) -> Void
    var onOpenInBrowser: () -> Void
    var onCopyURL: () -> Void
    var onFullScreen: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // One slim row: back and forward, the page, then the tools. It sits where the hidden title bar was.
            HStack(spacing: 6) {
                HeaderIcon(symbol: "chevron.left", help: "Back (⌘[)", enabled: state.canGoBack) { webView.goBack() }
                HeaderIcon(symbol: "chevron.right", help: "Forward (⌘])", enabled: state.canGoForward) { webView.goForward() }
                (Text(state.title.isEmpty ? state.host : state.title).fontWeight(.semibold)
                    + Text(state.title.isEmpty ? "" : "  \(state.host)").foregroundColor(.secondary))
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(state.title)
                    .padding(.leading, 2)
                Spacer(minLength: 6)
                if state.loading { ProgressView().controlSize(.mini) }
                if let c = state.cookies {
                    let what = c == .hidden ? "Hid this site's cookie pop-up without agreeing to it" : "Answered this site's cookie pop-up with the fewest cookies"
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .help(what)
                        .accessibilityLabel(what)
                }
                ZoomButtons(zoom: state.zoom, onStep: onZoom)
                HeaderIcon(symbol: state.copied ? "checkmark" : "link", help: state.copied ? "Copied" : "Copy the page's address (⌘⇧C)", action: onCopyURL)
                HeaderIcon(symbol: state.fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           help: state.fullScreen ? "Exit full screen (Esc or ⌃⌘F)" : "Full screen (⌃⌘F)", action: onFullScreen)
                HeaderIcon(symbol: "safari", help: "Open in your browser", action: onOpenInBrowser)
                HeaderIcon(symbol: "gearshape", help: "Settings", action: OpenSettings.now)
                HeaderIcon(symbol: "xmark", help: "Close (Esc)", action: onClose)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.headerHeight)
            .background(WindowDragArea(onDrag: onDrag))
            Divider()
            ZStack {
                WebViewHost(webView: webView)
                if let e = state.error {
                    Text(e).foregroundStyle(.red).font(.callout).padding()
                }
            }
        }
        .frame(minWidth: 360, minHeight: 300)
        .ignoresSafeArea()   // the panel's hidden title bar would otherwise push everything down by its height
    }

    static let headerHeight: CGFloat = 30
}

/// A small icon button for the preview's header, greyed out when it can't be used.
private struct HeaderIcon: View {
    let symbol: String
    let help: String
    var enabled = true
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(hover && enabled ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

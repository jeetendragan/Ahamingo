import AppKit
import AVFoundation
import SwiftUI
import WebKit

/// `ContextLens --site-demo <out folder> <local model> [lookup|link|fact|picture|cite|sum …] [-personPhotos NO]`: films the website's demos without
/// using the screen, and exits. The menu, the cards and the answers are real (an open source model, no Claude); the pages are
/// pictures of real ones, and the pointer, the key caps and the typing are staged. Waits are played faster, and say so.
/// `sum` needs no model: the app works sums out itself. `cite` needs none either: it replays an answer saved from `picture`, and films the preview of its source as it really opens.
@MainActor
enum SiteDemo {
    nonisolated static let size = CGSize(width: 800, height: 700)

    /// A page's picture and where the interesting words are in it, from the top left.
    struct Page { var image: NSImage; var words: [CGRect]; var text: String; var title: String }

    @MainActor private final class Stage: ObservableObject {
        @Published var page: Page?
        @Published var selected = false
        @Published var pointer = CGPoint(x: 560, y: 610)
        @Published var key = ""
        @Published var fast = false
        @Published var menu: SmartMenuModel?
        @Published var menuAt = CGPoint.zero
        @Published var card: LensViewModel?
        @Published var cardAt = CGPoint.zero
        @Published var preview: Page?
        @Published var scroll: CGFloat = 0
        @Published var previewAt = CGPoint(x: 336, y: 110)
        var previewSize = CGSize(width: 440, height: 560)
        var cardSize = CGSize(width: 420, height: 540)
        var onPreview: (URL, String) -> Void = { _, _ in }
        /// On a link the pointer is a hand, as in the app.
        @Published var hand = false
        /// The app's small note by the pointer (TermHUD), and where it is.
        @Published var note = ""
        var noteAt = CGPoint.zero
        let state = WebState()
        let blank = WKWebView()
    }

    private struct Scene: View {
        @ObservedObject var stage: Stage
        var size = SiteDemo.size
        /// Offscreen there's no blur, so glass gets a plain ground: what the blur makes of a white page.
        private static let frosted = Color(white: 0.965)

        var body: some View {
            ZStack(alignment: .topLeading) {
                Color.white
                if let p = stage.page {
                    Image(nsImage: p.image).resizable().frame(width: p.image.size.width, height: p.image.size.height)
                    if stage.selected {
                        ForEach(Array(p.words.enumerated()), id: \.offset) { _, r in
                            Rectangle().fill(Color(red: 0.70, green: 0.84, blue: 1)).blendMode(.multiply)
                                .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                        }
                    }
                }
                if let vm = stage.card {
                    LensView(vm: vm, onClose: {}, onPreview: stage.onPreview)
                        .frame(width: stage.cardSize.width, height: stage.cardSize.height)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Self.frosted))
                        .modifier(CardChrome())
                        .offset(x: stage.cardAt.x, y: stage.cardAt.y)
                        .id(ObjectIdentifier(vm))
                }
                if let p = stage.preview {
                    let s = stage.previewSize, top = WebPreviewView.headerHeight + 1
                    ZStack(alignment: .topLeading) {
                        Color(nsColor: .windowBackgroundColor)
                        WebPreviewView(state: stage.state, webView: stage.blank, onClose: {}, onDrag: {}, onZoom: { _ in },
                                       onOpenInBrowser: {}, onCopyURL: {}, onFullScreen: {})
                        Image(nsImage: p.image).resizable().frame(width: p.image.size.width, height: p.image.size.height)
                            .offset(y: -stage.scroll)
                            .frame(width: s.width, height: s.height - top, alignment: .topLeading).clipped()
                            .offset(y: top)
                    }
                    .frame(width: s.width, height: s.height)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .modifier(CardChrome())
                    .offset(x: stage.previewAt.x, y: stage.previewAt.y)
                }
                if let m = stage.menu {
                    SmartMenuView(vm: m, onClose: {}, onHeight: { _ in }, onHistory: {})
                        .fixedSize(horizontal: false, vertical: true)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Self.frosted))
                        .modifier(CardChrome())
                        .offset(x: stage.menuAt.x, y: stage.menuAt.y)
                        .id(ObjectIdentifier(m))
                }
                if !stage.note.isEmpty {
                    Text(stage.note).font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Self.frosted, in: Capsule()).overlay(Capsule().strokeBorder(.quaternary))
                        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                        .offset(x: stage.noteAt.x, y: stage.noteAt.y)
                }
                let cursor = stage.hand ? NSCursor.pointingHand : NSCursor.arrow
                Image(nsImage: cursor.image)
                    .offset(x: stage.pointer.x - cursor.hotSpot.x, y: stage.pointer.y - cursor.hotSpot.y)
                if !stage.key.isEmpty { chip(stage.key, 24, .semibold).offset(x: 40, y: size.height - 78) }
                if stage.fast { chip("▸▸ sped up", 14, .medium).opacity(0.75).offset(x: 40, y: size.height - 60) }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
        }

        private func chip(_ s: String, _ size: CGFloat, _ weight: Font.Weight) -> some View {
            Text(s).font(.system(size: size, weight: weight, design: .rounded)).foregroundStyle(.white)
                .padding(.horizontal, size * 0.75).padding(.vertical, size * 0.4)
                .background(RoundedRectangle(cornerRadius: size * 0.5).fill(Color(red: 0.16, green: 0.05, blue: 0.09).opacity(0.88)))
        }
    }

    static func runIfAsked() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--site-demo"), a.count > i + 2 else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .aqua)
        GlassBackground.withinWindow = true
        let which = Set(a.dropFirst(i + 3))
        Task { @MainActor in
            do {
                let dir = URL(fileURLWithPath: a[i + 1], isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if which.contains("lookup") { try await lookup(dir, a[i + 2]) }
                if which.contains("link") { try await link(dir) }
                if which.contains("fact") { try await fact(dir, a[i + 2]) }
                if which.contains("claim") { try await claim(dir, a[i + 2]) }
                if which.contains("term") { try await term(dir, a[i + 2]) }
                if which.contains("sum") { try await sum(dir) }
                if which.contains("cite") { try await cite(dir) }
                if which.contains("picture") { try await picture(dir, a[i + 2]) }
            } catch { print("error:", error.localizedDescription) }
            exit(0)
        }
        app.run()
    }

    // MARK: Pages

    /// Notices that depend on where and when you read (Wikipedia picks some by city) stay out of the picture.
    private static let tidy = "document.querySelectorAll('#siteNotice,#centralNotice,.cn-fundraising,.vector-sitenotice-container').forEach(e=>e.remove());"

    static func page(_ url: URL, width: CGFloat, height: CGFloat, zoom: CGFloat = 1, find: String?, before: String = "", settle: Double = 0) async throws -> Page {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: height), configuration: c)
        let window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        web.pageZoom = zoom
        if url.isFileURL { web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) } else { web.load(URLRequest(url: url)) }
        try await Task.sleep(for: .seconds(1))
        for _ in 0..<150 where web.isLoading { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(2))
        _ = try? await web.evaluateJavaScript(tidy + before + ";0")
        try await Task.sleep(for: .seconds(0.7 + settle))
        let js = """
        const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), nodes = []; let all = '';
        while (w.nextNode()) { const n = w.currentNode; if (!n.parentElement.closest('script,style,noscript')) { nodes.push([n, all.length]); all += n.data } }
        const spot = i => { let k = nodes.length - 1; while (nodes[k][1] > i) k--; return [nodes[k][0], i - nodes[k][1]] };
        const i = find ? all.indexOf(find) : -1; let rects = [];
        if (i >= 0) { const r = document.createRange(), s = spot(i), e = spot(i + find.length - 1); r.setStart(s[0], s[1]); r.setEnd(e[0], e[1] + 1);
          rects = [...r.getClientRects()].map(q => [q.x, q.y, q.width, q.height]) }
        return { rects, text: document.body.innerText.slice(0, 6000), title: document.title };
        """
        let got = try await web.callAsyncJavaScript(js, arguments: ["find": find ?? ""], contentWorld: .page) as? [String: Any] ?? [:]
        let snap = WKSnapshotConfiguration()
        snap.afterScreenUpdates = true
        let image = try await web.takeSnapshot(configuration: snap)
        var rects = (got["rects"] as? [[Double]] ?? []).map { CGRect(x: $0[0] * zoom, y: $0[1] * zoom, width: $0[2] * zoom, height: $0[3] * zoom) }
        // One bar per line: links inside the words bring rectangles of their own.
        var lines: [CGRect] = []
        for r in rects.sorted(by: { $0.midY < $1.midY }) where r.width > 1 {
            if let l = lines.last, abs(l.midY - r.midY) < 8 { lines[lines.count - 1] = l.union(r) } else { lines.append(r) }
        }
        rects = lines
        print("page \(url.lastPathComponent): \(image.size), words at \(rects)")
        return Page(image: image, words: rects, text: got["text"] as? String ?? "", title: got["title"] as? String ?? "")
    }

    // MARK: Filming

    /// Writes the stage to a movie, one frame at a time.
    @MainActor
    private final class Camera {
        let stage: Stage
        let host: NSView
        private let window: NSWindow, writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let w: Int, h: Int, size: CGSize, dir: URL, name: String
        private var clock = 0.0, last = Date()

        init(_ stage: Stage, _ dir: URL, _ name: String, size: CGSize = SiteDemo.size, bitRate: Int = 1_100_000, scale: CGFloat = 1.5) throws {
            self.stage = stage; self.dir = dir; self.name = name; self.size = size
            w = Int(size.width * scale / 2) * 2; h = Int(size.height * scale / 2) * 2
            host = NSHostingView(rootView: Scene(stage: stage, size: size))
            host.frame = NSRect(origin: .zero, size: size)
            window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            let mp4 = dir.appendingPathComponent(name + ".mp4")
            try? FileManager.default.removeItem(at: mp4)
            writer = try AVAssetWriter(outputURL: mp4, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]])
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
            writer.add(input)
            writer.startWriting()
            writer.startSession(atSourceTime: .zero)
        }

        /// Time that isn't filmed.
        func cut() { last = Date() }

        func still(_ file: String) throws {
            guard let cg = picture() else { return }
            try NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(file))
        }

        private func picture() -> CGImage? {
            let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            r.size = size
            host.cacheDisplay(in: host.bounds, to: r)
            return r.cgImage
        }

        private func draw(_ image: CGImage, _ data: UnsafeMutableRawPointer?, _ row: Int) -> CGContext? {
            let c = CGContext(data: data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            c?.interpolationQuality = .high
            c?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return c
        }

        func frame(speed: Double = 1) {
            let now = Date()
            clock += max(0.002, min(now.timeIntervalSince(last), 0.5)) / speed
            last = now
            guard input.isReadyForMoreMediaData, let cg = picture() else { return }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &pb)
            guard let pb else { return }
            CVPixelBufferLockBaseAddress(pb, [])
            _ = draw(cg, CVPixelBufferGetBaseAddress(pb), CVPixelBufferGetBytesPerRow(pb))
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(seconds: clock, preferredTimescale: 600))
        }

        func roll(_ seconds: Double) async {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { frame(); try? await Task.sleep(for: .milliseconds(12)) }
        }

        /// The pointer glides there.
        func move(to p: CGPoint, _ seconds: Double = 0.7) async {
            let from = stage.pointer, t0 = Date()
            while true {
                let t = min(1, Date().timeIntervalSince(t0) / seconds), e = t * t * (3 - 2 * t)
                stage.pointer = CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e)
                frame()
                if t >= 1 { return }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }

        func type(_ s: String, into set: (Character) -> Void) async {
            for c in s { set(c); await roll(0.055) }
        }

        /// Until the answer is done. The wait before its first words is played eight times faster, and the picture says so.
        func answer(_ vm: LensViewModel) async {
            let t0 = Date(); var first: Double?
            while vm.isWorking, Date().timeIntervalSince(t0) < 240 {
                let writing = !(vm.turns.last?.markdown.trimmed.isEmpty ?? true)
                if writing, first == nil { first = Date().timeIntervalSince(t0) }
                stage.fast = !writing && Date().timeIntervalSince(t0) > 0.8
                frame(speed: stage.fast ? 8 : writing ? 1.5 : 1)
                try? await Task.sleep(for: .milliseconds(12))
            }
            stage.fast = false
            print("\(name): first words \(first ?? -1)s, done \(Date().timeIntervalSince(t0))s, error \(vm.error ?? "-")\n\(vm.copyText)\nsources \(vm.sources.map(\.url))\n")
        }

        func finish() async {
            if let cg = picture(), let small = draw(cg, nil, 0)?.makeImage() {
                try? NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.82])?
                    .write(to: dir.appendingPathComponent(name + ".jpg"))
            }
            input.markAsFinished()
            await writer.finishWriting()
            print("\(name).mp4 \(clock)s", writer.error?.localizedDescription ?? "")
        }
    }

    private static let article = URL(fileURLWithPath: "Scripts/demo/article.html")

    private static func menu(_ c: CapturedContext, link: URL? = nil) -> SmartMenuModel {
        var cues = SmartCues(c, bundle: "com.apple.Safari", editable: false)
        cues.kind = .web
        cues.link = link
        return SmartMenuModel(cues: cues, actions: SmartGuess.candidates(cues).sorted { $0.score > $1.score }.prefix(6).map(\.action), earlier: nil)
    }

    private static func press(_ key: String, _ cam: Camera) async {
        cam.stage.key = key
        await cam.roll(0.8)
        cam.stage.key = ""
    }

    /// Explain a name, then ask a follow-up in the same card (its own film).
    private static func lookup(_ dir: URL, _ model: String) async throws {
        let stage = Stage(), name = "Morris Chang"
        stage.page = try await page(article, width: size.width, height: size.height, find: name)
        guard let at = stage.page?.words.first else { return print("no words") }
        var c = CapturedContext()
        c.appName = "Safari"; c.windowTitle = stage.page?.title; c.selection = name; c.pageText = stage.page?.text
        c.hoveredSentence = "When Morris Chang founded TSMC in 1987, few people thought a chipmaker could thrive without designing a single chip of its own."
        var cam = try Camera(stage, dir, "lookup")
        await cam.roll(0.8)
        await cam.move(to: CGPoint(x: at.maxX, y: at.midY))
        stage.selected = true
        await cam.roll(0.5)
        stage.key = "⌘1"
        await cam.roll(0.5)
        let m = menu(c)
        stage.menuAt = CGPoint(x: at.maxX + 14, y: at.maxY + 10)
        stage.menu = m
        await cam.roll(0.7)
        stage.key = ""
        await cam.roll(0.5)
        if let i = m.rows.firstIndex(where: { $0.action == .explain }) { m.hover(i) }
        await cam.roll(0.6)
        await press("↩", cam)
        stage.menu = nil
        let vm = LensViewModel()
        stage.cardAt = CGPoint(x: at.maxX + 14, y: 130)
        stage.card = vm
        vm.begin(.explain, context: c, client: OllamaClient(model: model, webSearch: true))
        await cam.answer(vm)
        await cam.roll(4)
        await cam.finish()

        cam = try Camera(stage, dir, "followup")
        await cam.roll(1.2)
        await cam.type("How old is he?") { vm.draft.append($0) }
        await cam.roll(0.4)
        let q = vm.draft
        vm.draft = ""
        vm.ask(q)
        await cam.answer(vm)
        await cam.roll(4)
        await cam.finish()
    }

    /// The shortcut on a link: the page opens beside it.
    private static func link(_ dir: URL) async throws {
        let stage = Stage(), url = URL(string: "https://en.wikipedia.org/wiki/Extreme_ultraviolet_lithography")!
        let make = "const w=document.createTreeWalker(document.body,4);while(w.nextNode()){const n=w.currentNode,i=n.data.indexOf('EUV lithography');if(i>=0){const r=document.createRange();r.setStart(n,i);r.setEnd(n,i+15);const a=document.createElement('a');a.href='\(url)';a.style.color='#0a58ca';r.surroundContents(a);break}}"
        stage.page = try await page(article, width: size.width, height: size.height, find: "EUV lithography", before: make)
        let web = try await page(url, width: 440, height: 1500, find: nil)
        guard let at = stage.page?.words.first else { return print("no words") }
        var c = CapturedContext()
        c.appName = "Safari"; c.windowTitle = stage.page?.title; c.hoveredWord = "EUV"; c.pageText = stage.page?.text
        c.hoveredSentence = "TSMC, in turn, depends on ASML, a Dutch company that is the only maker of machines for EUV lithography."
        let cam = try Camera(stage, dir, "link")
        await cam.roll(0.8)
        await cam.move(to: CGPoint(x: at.minX + 30, y: at.midY + 2))
        await cam.roll(0.4)
        stage.key = "⌘1"
        await cam.roll(0.5)
        let m = menu(c, link: url)
        stage.menuAt = CGPoint(x: at.minX + 44, y: at.maxY + 10)
        stage.menu = m
        await cam.roll(0.7)
        stage.key = ""
        m.hover(0)
        await cam.roll(0.9)
        await press("↩", cam)
        stage.menu = nil
        stage.state.title = web.title; stage.state.host = "en.wikipedia.org"; stage.state.loading = false
        stage.preview = web
        await cam.roll(1.6)
        await cam.move(to: CGPoint(x: 560, y: 420))
        let far = min(230, web.image.size.height - 540), t0 = Date()
        while stage.scroll < far {
            let t = min(1, Date().timeIntervalSince(t0) / 2.6)
            stage.scroll = far * t * t * (3 - 2 * t)
            cam.frame()
            try? await Task.sleep(for: .milliseconds(12))
        }
        await cam.roll(2.5)
        await cam.finish()
    }

    /// Plays back an answer a local model gave earlier (`picture`, 2026-12-27), so filming needs neither a model nor a search.
    private struct Replay: LLMClient {
        let model = "gemma4:26b"
        static let pages = [("https://en.wikipedia.org/wiki/EUV_lithography", "Extreme ultraviolet lithography - Wikipedia"),
                            ("https://en.wikipedia.org/wiki/ASML", "ASML Holding - Wikipedia"),
                            ("https://en.wikipedia.org/wiki/Extreme_ultraviolet", "Extreme ultraviolet - Wikipedia")]
        static let menu = SmartVerdict(order: ["explain"], questions: ["How does EUV lithography work?", "Why is ASML a monopoly in this field?"],
                                       why: "Researching semiconductor manufacturing technology")
        static let next = ["How does ASML make these machines?", "Why use tin droplets for light?", "What are the limits of 3nm nodes?"]
        static let answer = """
        # EUV lithography
        _Technology · Extreme ultraviolet photolithography_

        **In this context:** The critical manufacturing process used by foundries like TSMC to print the most advanced patterns on semiconductor chips.

        It is a specialized form of photolithography that uses [13.5 nm extreme ultraviolet light](https://en.wikipedia.org/wiki/EUV_lithography) to etch intricate circuits onto silicon wafers, enabling the production of tiny, high-performance transistors for [5nm and 3nm process nodes](https://en.wikipedia.org/wiki/EUV_lithography).

        - **Light Source:** Uses lasers fired at falling droplets of tin to create plasma that emits EUV radiation.
        - **Mechanism:** Employs a [reflective photomask](https://en.wikipedia.org/wiki/EUV_lithography) and highly polished mirrors rather than traditional lenses because EUV is absorbed by almost all materials, including air.
        - **Environment:** Requires a [high vacuum](https://en.wikipedia.org/wiki/Extreme_ultraviolet) for the light to travel without being absorbed.
        - **Market Monopoly:** [ASML](https://en.wikipedia.org/wiki/ASML) is currently the world's only commercial manufacturer of these systems.
        """
        func stream(system: String, messages: [[String: Any]], overrides: [String: Any],
                    onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
            await onEvent(.searching)
            try await Task.sleep(for: .seconds(7))
            for (url, title) in Self.pages { await onEvent(.searchResult(url: url, title: title)) }
            let words = Self.answer.split(separator: " ", omittingEmptySubsequences: false)
            for i in stride(from: 0, to: words.count, by: 4) {
                await onEvent(.text((i == 0 ? "" : " ") + words[i..<min(i + 4, words.count)].joined(separator: " ")))
                try await Task.sleep(for: .milliseconds(90))
            }
            await onEvent(.stopped(reason: "end_turn"))
        }
    }

    /// One look at a preview: how it was `at` seconds after it opened.
    private struct Look { var at: Double; var page: Page; var title: String; var host: String; var loading: Bool }

    /// Opens a source as the app does (`WebCard`, at its real size, with its search for the passage), out of sight, and keeps
    /// pictures of it until the highlight has faded.
    private static func looks(at url: URL, title: String, focus: PageFocus?, size: CGSize) async -> [Look] {
        let web = WebCard(url: url, title: title, owner: nil, size: size, dataStore: .nonPersistent(), focus: focus, onClose: { _ in })
        web.panel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        var all: [Look] = [], found: Double?
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 30 {
            let t = Date().timeIntervalSince(t0)
            _ = await web.run(tidy + "return 0")
            if let image = await web.snapshot() {
                all.append(Look(at: t, page: Page(image: image, words: [], text: "", title: ""), title: web.state.title, host: web.state.host, loading: web.state.loading))
            }
            if found == nil, let r = web.focusResult { found = t; print("passage after \(t)s: \(r)") }
            if let found, t > found + 3.2 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        web.panel.close()
        print("\(all.count) looks, picture \(all.last?.page.image.size ?? .zero)")
        return all
    }

    private static func linkView(_ label: String, in v: NSView) -> LinkTextView? {
        if let t = v as? LinkTextView, t.string.contains(label) { return t }
        for s in v.subviews { if let hit = linkView(label, in: s) { return hit } }
        return nil
    }

    /// The whole way: select, explain, rest the pointer on a linked source, and its page opens on the right with the passage
    /// highlighted. Also draws the README's picture (overview.png).
    private static func cite(_ dir: URL) async throws {
        let stage = Stage(), words = "EUV lithography", size = CGSize(width: 1500, height: 740)
        let label = CommandLine.arguments.first { $0.hasPrefix("label=") }.map { String($0.dropFirst(6)) } ?? "reflective photomask"
        // The suggested questions are saved ones too: asking for new ones would wake the local model.
        var set = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        set["suggestFollowUps"] = false
        UserDefaults.standard.setVolatileDomain(set, forName: UserDefaults.argumentDomain)
        let narrow = "const s=document.createElement('style');s.textContent='main{max-width:416px;margin:36px 0 0 36px}h1{white-space:normal;font-size:35px}body{font-size:18.5px;line-height:1.55}.d{font-size:18px;margin-bottom:20px}p{margin-bottom:16px}';document.head.append(s);"
        stage.page = try await page(article, width: size.width, height: size.height, find: words, before: narrow)
        guard let first = stage.page?.words.first, let at = stage.page?.words.last else { return print("no words") }
        // The sizes, the gap and the top edge are the app's own (LensController.openPreview).
        stage.cardSize = CardSizes.small
        stage.previewSize = CGSize(width: 560, height: 680)
        stage.cardAt = CGPoint(x: 490, y: 30)
        stage.previewAt = CGPoint(x: stage.cardAt.x + stage.cardSize.width + 10, y: 30)
        stage.pointer = CGPoint(x: 300, y: 660)
        var c = CapturedContext()
        c.appName = "Safari"; c.windowTitle = stage.page?.title; c.selection = words; c.pageText = stage.page?.text
        c.hoveredSentence = "TSMC, in turn, depends on ASML, a Dutch company that is the only maker of machines for EUV lithography."
        let cam = try Camera(stage, dir, "cite", size: size, bitRate: 2_000_000)
        await cam.roll(0.8)
        await cam.move(to: CGPoint(x: at.maxX, y: at.midY))
        stage.selected = true
        await cam.roll(0.5)
        stage.key = "⌘1"
        await cam.roll(0.5)
        let m = menu(c)
        stage.menuAt = CGPoint(x: min(first.minX + 20, 150), y: at.maxY + 10)
        stage.menu = m
        await cam.roll(0.7)
        stage.key = ""
        await cam.roll(0.3)
        m.apply(Replay.menu, by: Replay().model)
        await cam.roll(0.8)
        if let i = m.rows.firstIndex(where: { $0.action == .explain }) { m.hover(i) }
        await cam.roll(0.6)
        await press("↩", cam)
        stage.menu = nil
        let vm = LensViewModel()
        var asked: (URL, String)?
        stage.onPreview = { asked = ($0, $1) }
        stage.card = vm
        vm.begin(.explain, context: c, client: Replay())
        await cam.answer(vm)
        vm.debugSuggest(Replay.next)
        await cam.roll(1)

        // Onto the link. The card's own hover code gets the pointer and opens the preview after its usual wait.
        guard let text = linkView(label, in: cam.host), let layout = text.layoutManager, let box = text.textContainer else { return print("no link") }
        let glyphs = layout.glyphRange(forCharacterRange: (text.string as NSString).range(of: label), actualCharacterRange: nil)
        let r = layout.boundingRect(forGlyphRange: glyphs, in: box).offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        let inText = CGPoint(x: r.midX, y: r.midY + 2)
        var p = text.convert(inText, to: cam.host)
        if !cam.host.isFlipped { p.y = cam.host.bounds.height - p.y }
        print("link at \(p)")
        await cam.move(to: p, 1)
        stage.hand = true
        let move = NSEvent.mouseEvent(with: .mouseMoved, location: text.convert(inText, to: nil), modifierFlags: [], timestamp: 0,
                                      windowNumber: text.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        if let move { text.mouseMoved(with: move) }
        for _ in 0..<60 where asked == nil { await cam.roll(0.03) }
        guard let asked else { return print("the hover opened nothing") }
        print("hover opens \(asked.0)")
        let looks = await looks(at: asked.0, title: asked.1, focus: vm.focus(for: asked.0), size: stage.previewSize)
        cam.cut()

        let t0 = Date(), end = (looks.last?.at ?? 0) - 1   // held after that: the page's animated picture starts over with a blank
        while Date().timeIntervalSince(t0) < end {
            let t = Date().timeIntervalSince(t0)
            if let l = looks.last(where: { $0.at <= t }) ?? looks.first {
                stage.state.title = l.title; stage.state.host = l.host; stage.state.loading = l.loading
                stage.preview = l.page
            }
            cam.frame()
            try? await Task.sleep(for: .milliseconds(8))
        }
        await cam.roll(2.2)

        // The still: the steps together, with the passage lit as it is right after the page opens.
        if let lit = looks.last(where: { $0.at < end - 1.2 }) { stage.preview = lit.page }
        stage.menu = m
        await cam.roll(0)
        try await Task.sleep(for: .milliseconds(500))
        try cam.still("overview.png")
        stage.menu = nil
        try await Task.sleep(for: .milliseconds(300))
        await cam.finish()
    }

    /// A sum in a note: its answer is the menu's first row, Return copies it, and it's pasted in.
    private static func sum(_ dir: URL) async throws {
        let stage = Stage(), note = URL(fileURLWithPath: "Scripts/demo/budget.html"), words = "12*189*3+860"
        let size = CGSize(width: 600, height: 525)   // smaller than the others, so the menu reads well in the grid
        stage.pointer = CGPoint(x: 420, y: 440)
        guard let v = QuickMath.evaluate(words) else { return print("not a sum") }
        let blank = try await page(note, width: size.width, height: size.height, find: words)
        stage.page = blank
        let pasted = try await page(note, width: size.width, height: size.height, find: nil,
                                    before: "document.getElementById('answer').textContent=' \(QuickMath.format(v, grouping: false))';")
        guard let at = stage.page?.words.first else { return print("no words") }
        var c = CapturedContext()
        c.appName = "TextEdit"; c.windowTitle = stage.page?.title; c.selection = words; c.pageText = stage.page?.text
        let m = { let cues = SmartCues(c, bundle: "com.apple.TextEdit", editable: true)
            return SmartMenuModel(cues: cues, actions: SmartGuess.candidates(cues).sorted { $0.score > $1.score }.prefix(6).map(\.action), earlier: nil) }()
        print("menu \(m.rows.map(\.id)), first \(m.rows.first?.action.title(m.cues) ?? "-"), highlighted \(m.highlighted)")
        let cam = try Camera(stage, dir, "sum", size: size, scale: 2)
        await cam.roll(0.8)
        await cam.move(to: CGPoint(x: at.maxX, y: at.midY))
        stage.selected = true
        await cam.roll(0.6)
        stage.key = "⌘1"
        await cam.roll(0.5)
        stage.menuAt = CGPoint(x: at.maxX + 14, y: at.maxY + 10)
        stage.menu = m
        await cam.roll(0.8)
        stage.key = ""
        await cam.roll(1.4)
        await press("↩", cam)
        stage.menu = nil
        stage.noteAt = CGPoint(x: stage.pointer.x + 14, y: stage.pointer.y + 14)
        stage.note = "= \(QuickMath.format(v))  ·  copied"
        await cam.roll(1.6)
        stage.note = ""
        await cam.move(to: CGPoint(x: at.maxX + 30, y: at.midY), 0.5)
        stage.selected = false
        await cam.roll(0.3)
        stage.key = "⌘V"
        await cam.roll(0.4)
        stage.page = pasted
        await cam.roll(0.6)
        stage.key = ""
        await cam.move(to: CGPoint(x: at.maxX + 150, y: at.maxY + 90), 0.6)
        await cam.roll(2)
        // The picture shown before it plays: the menu with the answer on top.
        stage.page = blank
        stage.selected = true
        stage.menu = m
        stage.pointer = CGPoint(x: at.maxX, y: at.midY)
        try await Task.sleep(for: .milliseconds(300))
        try cam.still("sum.png")
        await cam.finish()
    }

    /// A claim on Wikipedia, and what newer numbers say.
    private static func fact(_ dir: URL, _ model: String) async throws {
        let stage = Stage(), claim = "accounting for approximately 70% of the global market share"
        stage.page = try await page(URL(string: "https://en.wikipedia.org/wiki/TSMC")!, width: size.width, height: size.height, zoom: 1, find: claim)
        guard let at = stage.page?.words.last else { return print("no words; the page reads:\n\(stage.page?.text.prefix(2500) ?? "")") }
        var c = CapturedContext()
        c.appName = "Safari"; c.windowTitle = stage.page?.title; c.url = "https://en.wikipedia.org/wiki/TSMC"; c.selection = claim
        c.pageText = stage.page?.text
        let cam = try Camera(stage, dir, "fact")
        await cam.roll(0.8)
        await cam.move(to: CGPoint(x: at.maxX, y: at.midY))
        stage.selected = true
        await cam.roll(0.5)
        stage.key = "⌘1"
        await cam.roll(0.5)
        let m = menu(c)
        stage.menuAt = CGPoint(x: min(at.maxX + 14, 460), y: min(at.maxY + 10, 420))
        stage.menu = m
        await cam.roll(0.7)
        stage.key = ""
        await cam.type("Is there a newer number?") { m.draft.append($0) }
        await cam.roll(0.3)
        await press("↩", cam)
        let q = m.draft
        stage.menu = nil
        let vm = LensViewModel()
        stage.cardAt = CGPoint(x: 356, y: 80)
        stage.card = vm
        vm.begin(.ask(q), context: c, client: OllamaClient(model: model, webSearch: true))
        await cam.answer(vm)
        await cam.roll(4)
        await cam.finish()
    }

    /// A public post on X, as anyone sees it signed out (X's own embed page), and whether what it says is true.
    private static func claim(_ dir: URL, _ model: String) async throws {
        let stage = Stage(), words = "A day on Venus is longer than a year on Venus"
        let post = "https://x.com/UberFacts/status/1963357081710329870"
        stage.page = try await page(URL(string: "https://platform.twitter.com/embed/Tweet.html?id=1963357081710329870&dnt=true")!,
                                    width: size.width, height: size.height, find: words,
                                    before: "document.body.style.cssText='width:350px;margin:70px 0 0 16px';"
                                        + "document.querySelectorAll('img').forEach(i=>{i.loading='eager';i.decoding='sync'});"
                                        + "setTimeout(()=>{document.title=[...document.images].map(i=>i.src+' '+i.complete+' '+i.naturalWidth+' '+getComputedStyle(i).opacity).join('|')},4000);", settle: 5)
        guard let at = stage.page?.words.last else { return print("no words; the page reads:\n\(stage.page?.text ?? "")") }
        var c = CapturedContext()
        c.appName = "Safari"; c.windowTitle = "UberFacts on X"; c.url = post; c.selection = words
        c.pageText = stage.page?.text
        print("images: \(stage.page?.title ?? "")\npage text:\n\(c.pageText ?? "")\n")
        let cam = try Camera(stage, dir, "claim")
        await cam.roll(1)
        await cam.move(to: CGPoint(x: at.maxX, y: at.midY))
        stage.selected = true
        await cam.roll(0.5)
        stage.key = "⌘1"
        await cam.roll(0.5)
        let m = menu(c)
        stage.menuAt = CGPoint(x: min(at.maxX + 14, 460), y: min(at.maxY + 10, 420))
        stage.menu = m
        await cam.roll(0.7)
        stage.key = ""
        await cam.type("Is this true?") { m.draft.append($0) }
        await cam.roll(0.3)
        await press("↩", cam)
        let q = m.draft
        stage.menu = nil
        let vm = LensViewModel()
        stage.cardAt = CGPoint(x: 374, y: 70)
        stage.card = vm
        vm.begin(.ask(q), context: c, client: OllamaClient(model: model, webSearch: true))
        await cam.answer(vm)
        await cam.roll(4)
        await cam.finish()
    }

    /// Shorthand in a made-up team chat, explained for what it means there.
    private static func term(_ dir: URL, _ model: String) async throws {
        let stage = Stage(), word = "k8s"
        stage.page = try await page(URL(fileURLWithPath: "Scripts/demo/chat.html"), width: size.width, height: size.height, find: word)
        guard let at = stage.page?.words.first else { return print("no words") }
        var c = CapturedContext()
        c.appName = "Safari"; c.windowTitle = stage.page?.title; c.selection = word; c.pageText = stage.page?.text
        c.hoveredSentence = "I'm moving the order page to k8s tonight, so it can add more copies of itself when a crowd shows up."
        let cam = try Camera(stage, dir, "term")
        await cam.roll(1)
        await cam.move(to: CGPoint(x: at.midX, y: at.midY + 3))
        stage.selected = true
        await cam.roll(0.5)
        stage.key = "⌘1"
        await cam.roll(0.5)
        stage.menuAt = CGPoint(x: at.maxX + 14, y: at.maxY + 10)
        stage.menu = menu(c)
        await cam.roll(0.9)
        await press("↩", cam)
        stage.menu = nil
        let vm = LensViewModel()
        stage.cardAt = CGPoint(x: 374, y: 70)
        stage.card = vm
        vm.begin(.explain, context: c, client: OllamaClient(model: model, webSearch: true))
        await cam.answer(vm)
        await cam.roll(4)
        await cam.finish()
    }

    /// The README's picture: selected words, the menu with the model's order and questions, and the answer, side by side.
    private static func picture(_ dir: URL, _ model: String) async throws {
        let stage = Stage(), words = "EUV lithography", size = CGSize(width: 1210, height: 690)
        stage.page = try await page(article, width: size.width, height: size.height, find: words)
        guard let at = stage.page?.words.first else { return print("no words") }
        var c = CapturedContext()
        c.appName = "Safari"; c.windowTitle = stage.page?.title; c.selection = words; c.pageText = stage.page?.text
        c.hoveredSentence = "TSMC, in turn, depends on ASML, a Dutch company that is the only maker of machines for EUV lithography."
        let m = menu(c)
        m.apply(await SmartRanker.ask(m.cues, choices: m.rows.map(\.action), page: c.pageText, earlier: nil, image: nil,
                                      client: OllamaClient(model: model, webSearch: false)), by: model)
        if let i = m.rows.firstIndex(where: { $0.action == .explain }) { m.hover(i) }
        let vm = LensViewModel()
        vm.begin(.explain, context: c, client: OllamaClient(model: model, webSearch: true))
        for _ in 0..<1200 where vm.isWorking { try await Task.sleep(for: .milliseconds(200)) }
        try await Task.sleep(for: .seconds(6))   // the suggested questions
        print("menu \(m.rows.map(\.id))\n\(vm.copyText)\nsources \(vm.sources.map(\.url)) error \(vm.error ?? "-")")
        stage.selected = true
        stage.pointer = CGPoint(x: at.maxX, y: at.midY)
        stage.menu = m
        stage.menuAt = CGPoint(x: at.minX + 60, y: at.maxY + 10)
        stage.card = vm
        stage.cardAt = CGPoint(x: 760, y: 75)
        let host = NSHostingView(rootView: Scene(stage: stage, size: size))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        try await Task.sleep(for: .seconds(2))
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        r.size = size
        host.cacheDisplay(in: host.bounds, to: r)
        try r.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("overview.png"))
    }
}

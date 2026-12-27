import AppKit
import AVFoundation
import SwiftUI

/// `ContextLens --ask-demo <out folder> <local model> -metricsEnabled NO`: films ask mode without using the screen, and exits.
/// The card and its answers are real (an open source model, no Claude); the page and the typing are staged.
@MainActor
enum AskDemo {
    private final class Stage: ObservableObject {
        @Published var caption = ""
        @Published var card: LensViewModel?
    }

    private struct Scene: View {
        @ObservedObject var stage: Stage
        static let size = CGSize(width: 1040, height: 620)

        var body: some View {
            ZStack(alignment: .topLeading) {
                Color(red: 0.984, green: 0.98, blue: 0.97)
                VStack(alignment: .leading, spacing: 16) {
                    Text("SAMPLE ARTICLE").font(.system(size: 11, weight: .semibold)).tracking(1).foregroundStyle(.brown)
                    Text("The machine behind every chip").font(.system(size: 32, weight: .semibold, design: .serif))
                    Text("TSMC, in turn, depends on ASML, a Dutch company that is the only maker of machines for EUV lithography.")
                    Text("The finished dies are then joined to stacks of HBM using a packaging step called ")
                        + Text(hit).foregroundColor(.accentColor).underline()
                        + Text(", which has been the tightest bottleneck in the AI buildout.")
                }
                .font(.system(size: 19, design: .serif)).lineSpacing(6)
                .frame(width: 480, alignment: .leading).padding(.leading, 44).padding(.top, 60)
                if let vm = stage.card {
                    LensView(vm: vm, onClose: {})
                        .frame(width: 420, height: 510).modifier(CardChrome())
                        .offset(x: 575, y: 50)
                        .id(ObjectIdentifier(vm))
                }
                if !stage.caption.isEmpty {
                    Text(stage.caption).font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 11).fill(Color.black.opacity(0.8)))
                        .offset(x: 44, y: 540)
                }
            }
            .frame(width: Self.size.width, height: Self.size.height)
        }
        private var hit: AttributedString { var a = AttributedString("CoWoS"); a.backgroundColor = .yellow.opacity(0.5); return a }
    }

    private static func context() -> CapturedContext {
        var c = CapturedContext()
        c.appName = "Safari"; c.windowTitle = "The machine behind every chip"; c.selection = "CoWoS"
        c.hoveredSentence = "The finished dies are then joined to stacks of HBM using a packaging step called CoWoS, which has been the tightest bottleneck in the AI buildout."
        c.pageText = "Today Nvidia, AMD and Apple all depend on TSMC. TSMC, in turn, depends on ASML. " + c.hoveredSentence!
        return c
    }

    static func runIfAsked() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--ask-demo"), a.count > i + 2 else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .aqua)
        GlassBackground.withinWindow = true
        Task { @MainActor in
            do { try await film(to: URL(fileURLWithPath: a[i + 1], isDirectory: true), model: a[i + 2]) }
            catch { print("error:", error.localizedDescription) }
            exit(0)
        }
        app.run()
    }

    private static func film(to dir: URL, model: String) async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stage = Stage(), size = Scene.size
        let host = NSHostingView(rootView: Scene(stage: stage))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host

        let mp4 = dir.appendingPathComponent("ask-mode.mp4")
        try? FileManager.default.removeItem(at: mp4)
        let writer = try AVAssetWriter(outputURL: mp4, fileType: .mp4)
        let w = Int(size.width * 2), h = Int(size.height * 2)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        func rep() -> NSBitmapImageRep {
            let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            r.size = size
            host.cacheDisplay(in: host.bounds, to: r)
            return r
        }
        func still(_ name: String) { try? rep().representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png")) }
        var clock = 0.0, last = Date()
        func frame(speed: Double) {
            let now = Date()
            clock += max(0.001, min(now.timeIntervalSince(last), 0.5)) / speed
            last = now
            guard input.isReadyForMoreMediaData, let cg = rep().cgImage else { return }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &pb)
            guard let pb else { return }
            CVPixelBufferLockBaseAddress(pb, [])
            CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
                .draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(seconds: clock, preferredTimescale: 600))
        }
        func roll(_ seconds: Double) async {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { frame(speed: 1); try? await Task.sleep(for: .milliseconds(30)) }
        }
        /// Until the answer is done; the wait before its first words is played faster.
        func answer(_ vm: LensViewModel) async {
            let t0 = Date(); var first: Double?
            while vm.isWorking, Date().timeIntervalSince(t0) < 120 {
                let writing = !(vm.turns.last?.markdown.trimmed.isEmpty ?? true)
                if writing, first == nil { first = Date().timeIntervalSince(t0) }
                frame(speed: writing ? 1 : 4)
                try? await Task.sleep(for: .milliseconds(30))
            }
            print("first words \(first ?? -1)s, done \(Date().timeIntervalSince(t0))s, mode \(vm.mode), error \(vm.error ?? "-")\n\(vm.copyText)\n")
        }
        func press() async -> LensViewModel {
            stage.caption = "⌥`"
            await roll(0.8)
            let vm = LensViewModel()
            vm.showReading(askFirst: true)
            stage.card = vm
            vm.start(context: context(), client: OllamaClient(model: model, webSearch: true))
            return vm
        }
        func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what) }

        await roll(1.2)
        // 1. Start typing: the explanation stops and the card takes the question.
        var vm = await press()
        check(vm.isWorking && vm.mode == .explain && vm.choosing, "opens explaining")
        await roll(1.3)
        still("1-opens")
        stage.caption = "Just start typing"
        for c in "Why can't TSMC just make more of it?" {
            vm.draft.append(c)
            await roll(0.06)
        }
        check(!vm.isWorking && vm.mode == .ask, "typing stops the explanation")
        await roll(0.8)
        still("2-typing")
        stage.caption = "Return"
        let q = vm.draft
        vm.draft = ""
        vm.ask(q)
        await roll(1)
        stage.caption = ""
        await answer(vm)
        check(vm.turns.count == 1 && vm.turns[0].question == q && vm.error == nil, "answers the question")
        await roll(3.5)
        still("3-answer")

        // 2. Tab goes back and forth.
        stage.card = nil
        await roll(0.5)
        vm = await press()
        await roll(1)
        stage.caption = "Tab"
        vm.toggleMode()
        check(!vm.isWorking && vm.mode == .ask, "Tab asks")
        await roll(2.2)
        still("4-tab")
        stage.caption = "Tab again"
        vm.toggleMode()
        check(vm.isWorking && vm.mode == .explain, "Tab explains again")
        await roll(1)
        stage.caption = ""
        await answer(vm)
        check(vm.turns[0].question == nil && vm.error == nil && !vm.turns[0].markdown.isEmpty, "explains")
        for _ in 0..<600 where vm.suggestions.isEmpty { frame(speed: 1); try? await Task.sleep(for: .milliseconds(50)) }
        check(!vm.suggestions.isEmpty, "suggests what to ask next: \(vm.suggestions)")
        await roll(3)
        still("5-wut")

        // Not filmed: the ask shortcut opens a card that waits for a question, even when Settings says "Just explains it".
        let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(args.merging(["cardOpening": "explainOnly"]) { $1 }, forName: UserDefaults.argumentDomain)
        vm = LensViewModel()
        vm.showReading(askFirst: true, ask: true)
        vm.start(context: context(), client: OllamaClient(model: model, webSearch: false))
        check(!vm.isWorking && vm.mode == .ask && vm.choosing && vm.menu.map(\.key) == ["snip", "summarize", "type"] && !vm.counting,
              "the ask shortcut opens the snip menu and waits for a pick")
        vm.moveHighlight(1)
        check(vm.highlighted == 1 && !vm.counting, "↓ moves to Summarize my view")
        vm.choose(1)
        for _ in 0..<40 where !vm.menu.isEmpty { try? await Task.sleep(for: .milliseconds(25)) }
        check(vm.menu.isEmpty && vm.turns[0].question == AskStarters.summarize && vm.isWorking, "Return summarizes")
        vm.cancel()
        UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain)

                // Not filmed: a question about something else is answered like a web search, without the screen.
        vm = LensViewModel()
        vm.showReading(askFirst: true, ask: true)
        vm.start(context: context(), client: OllamaClient(model: model, webSearch: true))
        vm.ask("what is pasadena?")
        for _ in 0..<600 where vm.scope == nil { try? await Task.sleep(for: .milliseconds(50)) }
        check(vm.scope == .general, "an unrelated question searches the web (scope \(vm.scope?.rawValue ?? "-"))")
        await answer(vm)
        check(vm.copyText.lowercased().contains("california"), "and answers it")
        vm.switchScope()
        check(vm.scope == .screen && vm.isWorking, "switching uses the page instead")
        vm.cancel()
        vm = LensViewModel()
        vm.showReading(askFirst: true, ask: true)
        vm.start(context: context(), client: OllamaClient(model: model, webSearch: false))
        vm.ask("who makes it?")
        check(vm.scope == .screen, "a question about the screen uses it")
        vm.cancel()

        // Not filmed: asking while the screen is still being read waits for it.
        vm = LensViewModel()
        vm.showReading()
        vm.ask("Who makes it?")
        vm.start(context: context(), client: OllamaClient(model: model, webSearch: false))
        check(vm.turns[0].question == "Who makes it?" && vm.isWorking && vm.queued == nil, "a question asked while reading is kept")
        vm.cancel()

        input.markAsFinished()
        await writer.finishWriting()
        print("film \(clock)s", writer.error?.localizedDescription ?? "")
    }
}

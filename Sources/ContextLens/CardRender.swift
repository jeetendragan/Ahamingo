import AppKit
import AVFoundation
import SwiftUI

/// `ContextLens --render-card <out.png> [light|dark]`: draws a card with sample content to a PNG and exits.
/// For design reviews without the hotkey, an API call or an unlocked screen.
@MainActor
enum CardRender {
    /// `ContextLens --local-test <model> <term> <page text>`: what an open source model answers, without the screen.
    private static func localTest(_ a: [String]) {
        Task { @MainActor in
            do {
                var ctx = CapturedContext()
                ctx.appName = "Safari"; ctx.hoveredWord = a[1]; ctx.pageText = a[2]
                ctx.hoveredSentence = a[2].components(separatedBy: ". ").first { $0.contains(a[1]) }
                let t0 = Date()
                var card = "", urls: [String] = [], first = 0.0
                try await OllamaClient(model: a[0], webSearch: true).stream(system: Prompt.system, messages: [["role": "user", "content": Prompt.userContent(for: ctx)]]) { e in
                    switch e {
                    case .text(let s): if card.isEmpty { first = Date().timeIntervalSince(t0) }; card += s
                    case .searching: card = ""
                    case .searchResult(let u, _): urls.append(u)
                    case .notice(let s): print("NOTICE:", s)
                    default: break
                    }
                }
                print(card, "\nsources:", urls, "\nfirst text \(first)s, total \(Date().timeIntervalSince(t0))s\n")
                let t1 = Date(), args0 = CommandLine.arguments
                let parser = TermFinder.LineParser(text: a[2]) { print("-", $0.text, "|", $0.kind, "|", $0.gloss) }
                try await OllamaClient(model: a[0], webSearch: false).stream(system: TermFinder.system(limit: 12), messages: [["role": "user", "content": "App: Safari\n\nVisible text:\n\(a[2])"]], overrides: ["max_tokens": 1800]) { e in
                    if case .text(let s) = e { parser.feed(s); if args0.contains("raw") { print(s, terminator: "") } }
                }
                parser.flush()
                print("terms \(Date().timeIntervalSince(t1))s")
            } catch { print("error:", error.localizedDescription) }
            exit(0)
        }
        NSApplication.shared.run()
    }

    /// `ContextLens --ask-test <model> "<question>" [-then "<follow-up>" …] [-steps n]`: a general question asked as the
    /// card asks it, with the extra search steps, printing what was done at each turn.
    private static func askTest(_ a: [String]) {
        Task { @MainActor in
            let model = a[0]
            var questions = [a[1]], steps = 3
            var i = 2
            while i + 1 < a.count {
                if a[i] == "-then" { questions.append(a[i + 1]) } else if a[i] == "-steps" { steps = Int(a[i + 1]) ?? 3 }
                i += 2
            }
            var history: [[String: Any]] = []
            for (n, q) in questions.enumerated() {
                history.append(["role": "user", "content": n == 0 ? Prompt.generalQuestion(q) : q])
                let t0 = Date()
                var answer = "", log: [String] = []
                do {
                    try await SearchSteps.$allowed.withValue(steps) {
                        try await OllamaClient(model: model, webSearch: true).stream(system: Prompt.general, messages: history) { e in
                            switch e {
                            case .text(let s): answer += s
                            case .searching: answer = ""; log.append("search")
                            case .step(let s): log.append(s)
                            default: break
                            }
                        }
                    }
                } catch { print("error:", error.localizedDescription) }
                print("Q: \(q)\nsteps: \(log)\n\(answer.trimmed)\n(\(String(format: "%.1f", Date().timeIntervalSince(t0)))s)\n")
                history.append(["role": "assistant", "content": answer])
            }
            SearXNG.stop()
            exit(0)
        }
        NSApplication.shared.run()
    }

    /// `ContextLens --follow-test <model> <lines.tsv>`: for each line (what's selected, its sentence, the follow-up) opens a card
    /// as the app does, asks the follow-up in it and prints both answers as one JSON line. Set LAT_SEARCH_CACHE=<file> so runs
    /// compare the same search results.
    private static func followTest(_ model: String, _ file: String) {
        Task { @MainActor in
            for line in ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").components(separatedBy: "\n") {
                let f = line.components(separatedBy: "\t")
                guard f.count >= 3 else { continue }
                var c = CapturedContext()
                c.appName = "Safari"; c.selection = f[0]; c.hoveredSentence = f[1]; c.pageText = f[1]
                let vm = LensViewModel()
                vm.begin(.explain, context: c, client: OllamaClient(model: model, webSearch: true))
                for ask in [nil, f[2]] {
                    if let ask { vm.ask(ask) }
                    while vm.isWorking { try? await Task.sleep(for: .milliseconds(50)) }
                }
                let out = ["name": f[0], "card": vm.turns.first?.markdown ?? "", "answer": vm.turns.last?.markdown ?? "", "error": vm.error ?? ""]
                if let d = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .withoutEscapingSlashes]) {
                    print(String(decoding: d, as: UTF8.self)); fflush(stdout)
                }
                vm.cancel()
            }
            SearXNG.stop()
            exit(0)
        }
        NSApplication.shared.run()
    }

    static func runIfAsked() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--follow-test"), args.count > i + 2 { followTest(args[i + 1], args[i + 2]) }
        if let i = args.firstIndex(of: "--ask-test"), args.count > i + 2 { askTest(Array(args[(i + 1)...])) }
        if let i = args.firstIndex(of: "--eval"), args.count > i + 3 {
            Task { @MainActor in
                do { try await ModelEval.run(cases: args[i + 1], out: args[i + 2], model: args[i + 3], runs: args.count > i + 4 ? Int(args[i + 4]) ?? 1 : 1) }
                catch { print("error:", error.localizedDescription) }
                SearXNG.stop()
                exit(0)
            }
            NSApplication.shared.run()
        }
        // --log-cases <folder> [all]: rated answers in the interaction log (or every answer) as benchmark cases, for --eval.
        if let i = args.firstIndex(of: "--log-cases"), args.count > i + 1 {
            do { print(try LogCases.export(from: InteractionLog.shared.directory, to: URL(fileURLWithPath: args[i + 1]), ratedOnly: !args.contains("all")), "cases") }
            catch { print("error:", error.localizedDescription); exit(1) }
            exit(0)
        }
        // --search-test <provider> <query>: what Settings' Test button does. Add -customSearchURL "…" and so on for the custom one.
        if let i = args.firstIndex(of: "--search-test"), args.count > i + 2, let p = SearchProvider(rawValue: args[i + 1]) {
            Task { @MainActor in
                do { for h in try await p.search(args[i + 2]) { print(h.title, "|", h.url, "|", h.text.prefix(80)) } }
                catch { print("error:", error.localizedDescription) }
                SearXNG.stop()
                exit(0)
            }
            NSApplication.shared.run()
        }
        if let i = args.firstIndex(of: "--local-test"), args.count > i + 3 { localTest(Array(args[(i + 1)...])) }
        if let i = args.firstIndex(of: "--render-typing"), i + 1 < args.count {
            // The Typing experience settings, and each preset's box mid-question.
            let dark = args.contains("dark")
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = HStack(alignment: .top, spacing: 16) {
                Form {
                    Section("In a form, mid-question") { TypingPreview(feel: .playful, initial: "asdasds") }
                    TypingExperienceSection()
                }.formStyle(.grouped).frame(width: 520, height: 820)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(TypingFeel.presets, id: \.0) { p in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.0).font(.system(size: 12, weight: .semibold))
                            TypingPreview(feel: p.1, initial: "when does rubin s")
                            TypingPreview(feel: p.1, initial: "who won the 2026 world cup and where was the final")
                        }
                    }
                }
                .frame(width: 440)
                .padding(.top, 20)
            }
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        if args.contains("--voices") {
            // The voices Settings › Personality lists, and what each one resolves to when it speaks.
            for v in PersonaVoice.voices {
                print(v.identifier, "->", PersonaVoice.voice(for: v.identifier)?.identifier ?? "nil",
                      AVSpeechSynthesisVoice(identifier: v.identifier) == nil ? "(identifier lookup fails)" : "")
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-settings"), i + 1 < args.count {
            // Every Settings section, as the window draws it, to <dir>/<section>.png. Optional: dark, persona=<id>, tall.
            let dark = args.contains("dark")
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            if let p = args.first(where: { $0.hasPrefix("persona=") }), let found = Persona.builtIns.first(where: { "persona=" + $0.id == p }) {
                PersonaStore.shared.select(found, look: false)
            }
            if let icon = NSImage(contentsOfFile: "Resources/AppIcon.icns") { app.applicationIconImage = icon }
            let height: CGFloat = args.contains("tall") ? 1600 : 600
            CardHistory.shared.showOnly(HistorySamples.all)
            let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            HistorySection.sampleLog = 48_200_000
            let a = ClearHistory.question(chats: 38, log: true)
            a.window.appearance = app.appearance
            a.layout()
            if let v = a.window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("clear-history.png"))
            }
            for s in SettingsSection.allCases where s != .health {
                let host = NSHostingView(rootView: SettingsView(initial: s).frame(width: 960, height: height)
                    .environment(\.colorScheme, dark ? .dark : .light))
                host.frame = NSRect(x: 0, y: 0, width: 960, height: height)
                let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                w.appearance = app.appearance
                w.contentView = host
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                host.layoutSubtreeIfNeeded()
                let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: rep)
                let name = s.rawValue.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-home"), i + 1 < args.count {
            // The main window as it opens, with its title bar: waving, at rest, a chat, no chats, settings. Made-up chats. Optional: dark.
            let dark = args.contains("dark")
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            CardHistory.shared.showOnly(HistorySamples.all)
            let home = HomeModel.shared
            struct Canned: LLMClient {
                let model = "canned"
                func stream(system: String, messages: [[String: Any]], overrides: [String: Any],
                            onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
                    await onEvent(.text("Mostly to show they're content. Cats also purr when they're stressed or hurt, possibly to **calm themselves**.\n\n- **Happy purrs** come with half-closed eyes and a loose body.\n- **Worried purrs** come with a crouch or flat ears."))
                    await onEvent(.stopped(reason: "end_turn"))
                }
            }
            home.makeClient = { Canned() }
            let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: SettingsView.size),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.contentViewController = NSHostingController(rootView: SettingsView(initial: .chats))
            w.setContentSize(SettingsView.size)
            func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
            func shot(_ name: String) {
                guard let v = w.contentView?.superview else { return }
                v.layoutSubtreeIfNeeded()
                let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
            }
            wait(0.4)
            for k in 0..<(args.contains("frames") ? 24 : 0) { if k == 0 { home.newChat() }; wait(0.08); shot("wave-\(k)") }
            home.newChat(); wait(0.5); shot("waving")
            wait(2.2); shot("home")
            home.vm.ask("Why do cats purr?"); wait(0.8)
            home.vm.debugSuggest(["Do big cats purr?", "How do cats make the sound?"]); wait(0.4); shot("chat")
            home.open(HistorySamples.all[0]); wait(0.6); shot("saved")
            home.newChat()
            openSettings(.general); wait(0.6); shot("settings")
            openSettings(.editing); wait(0.4); shot("settings-page")
            openSettings(.chats)
            UserDefaults.standard.set(false, forKey: "sideList"); wait(2.6); shot("side-hidden")
            UserDefaults.standard.removeObject(forKey: "sideList")
            CardHistory.shared.showOnly([]); wait(2.6); shot("no-chats")
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-swipe"), i + 1 < args.count {
            // Swiping a chat away, in the window's list and in the pop-up. Made-up chats. Optional: dark, frames.
            let dark = args.contains("dark")
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            GlassBackground.withinWindow = true
            let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
            func window(_ v: some View, _ size: NSSize) -> NSWindow {
                let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                w.contentView = NSHostingView(rootView: v.background(Color(nsColor: .windowBackgroundColor)))
                w.setContentSize(size)
                w.orderFrontRegardless()
                return w
            }
            func shot(_ w: NSWindow, _ name: String) {
                guard let v = w.contentView else { return }
                v.layoutSubtreeIfNeeded()
                let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
            }
            let side = HistoryModel(), pop = HistoryModel()
            for (vm, name) in [(side, "side"), (pop, "popup")] {
                CardHistory.shared.showOnly(HistorySamples.all)
                let id = CardHistory.shared.cards[1].id
                let s = SwipeRow()
                s.delete = { CardHistory.shared.delete($0) }
                vm.swipe = s
                vm.highlighted = -1
                let w = name == "side"
                    ? window(ChatList(vm: vm, accent: PersonaStore.active.color, narrow: true, focus: false, titles: true).padding(10), NSSize(width: 240, height: 300))
                    : window(HistoryView(vm: vm, onClose: {}), HistoryView.size)
                wait(0.4)
                var n = 0
                func f() { if args.contains("frames") { shot(w, String(format: "\(name)-%03d", n)); n += 1 } }
                for _ in 0..<10 { f() }
                shot(w, "\(name)-rest")
                _ = s.take(.began, over: id)
                for _ in 0..<14 { _ = s.take(.moved, dx: -SwipeRow.shows / 12); wait(0.03); f() }
                _ = s.take(.ended)
                for _ in 0..<30 { wait(0.03); f() }
                shot(w, "\(name)-open")
                s.finish(id)
                for _ in 0..<26 { wait(0.03); f() }
                shot(w, "\(name)-deleted")
                w.orderOut(nil)
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-history"), i + 1 < args.count {
            // Previous chats, with sample cards (nothing read from or written to disk).
            let dark = args.contains("dark")
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            GlassBackground.withinWindow = true
            CardHistory.shared.showOnly(args.contains("empty") ? [] : HistorySamples.all)
            let vm = HistoryModel()
            let view = HistoryView(vm: vm, onClose: {})
                .padding(24)
                .background(LinearGradient(colors: dark ? [Color(white: 0.16), Color(white: 0.10)] : [Color(white: 0.93), Color(white: 0.86)], startPoint: .top, endPoint: .bottom))
                .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        if let i = args.firstIndex(of: "--render-smart"), i + 1 < args.count {
            // The one-shortcut menu in three places: your own text in a doc, a paper, a web page with nothing selected.
            if args.contains("update") { Updater.shared.pretend(Updater.sample) }
            let dark = args.contains("dark")
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            GlassBackground.withinWindow = true
            let menus = SmartSamples.all.map { s -> SmartMenuModel in
                let vm = SmartMenuModel(cues: s.cues, actions: SmartGuess.candidates(s.cues).sorted { $0.score > $1.score }.prefix(6).map(\.action), earlier: s.earlier)
                if let v = s.verdict { vm.apply(v, by: "gemma4:26b") }
                if s.thinking { vm.startThinking() }
                if let d = s.draft { vm.draft = d }
                return vm
            }
            let view = HStack(alignment: .top, spacing: 18) {
                ForEach(Array(menus.enumerated()), id: \.offset) { _, vm in
                    SmartMenuView(vm: vm, onClose: {}, onHeight: { _ in }, onHistory: {})
                }
            }
            .padding(24)
            .background(LinearGradient(colors: dark ? [Color(white: 0.16), Color(white: 0.10)] : [Color(white: 0.93), Color(white: 0.86)], startPoint: .top, endPoint: .bottom))
            .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        if let i = args.firstIndex(of: "--smart-rank"), i + 1 < args.count {
            // What a model makes of the sample places: its order, questions and guess, and how long it took.
            let model = args[i + 1]
            Task { @MainActor in
                let client: any LLMClient = model == "claude" ? ClaudeClient(apiKey: AppSettings.shared.apiKey ?? "", model: TermFinder.model, webSearch: false)
                    : OllamaClient(model: model, webSearch: false)
                for s in SmartSamples.all {
                    let actions = SmartGuess.candidates(s.cues).sorted { $0.score > $1.score }.prefix(6).map(\.action)
                    let t0 = Date()
                    let v = await SmartRanker.ask(s.cues, choices: Array(actions), page: s.page, earlier: nil, image: nil, client: client)
                    print("\(s.name): guess \(actions.map(\.key)) → model \(v?.order ?? []) q=\(v?.questions ?? []) why=\(v?.why ?? "-") (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)")
                }
                exit(0)
            }
            NSApplication.shared.run()
        }
        if let i = args.firstIndex(of: "--render-backdrop"), i + 1 < args.count {
            // The Card background slider's preview at four strengths, for a look at both ends.
            let dark = args.contains("dark")
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = HStack(spacing: 12) {
                ForEach([0.0, 0.5, 0.85, 1.0], id: \.self) { v in
                    VStack(spacing: 6) {
                        BackdropPreview(fixed: v).frame(width: 300)
                        Text(v == 0 ? "Glass" : v == 1 ? "Solid" : "\(Int(v * 100))%\(v == 0.85 ? " (default)" : "")").font(.system(size: 12, weight: .medium))
                    }
                }
            }
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        guard let i = args.firstIndex(of: "--render-card"), i + 1 < args.count else { return }
        if args.contains("update") { Updater.shared.pretend(Updater.sample) }   // an update is waiting
        let out = URL(fileURLWithPath: args[i + 1])
        let extra = Set(args.dropFirst(i + 2))
        let dark = extra.contains("dark")
        GlassBackground.withinWindow = true
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

        let vm = LensViewModel()
        vm.contextSummary = "Safari · “Jensen Huang”"
        vm.turns = [Turn(markdown: """
            # Jensen Huang
            _Person · Co-founder and CEO of Nvidia_
            Huang has led Nvidia since [founding it in 1993](https://en.wikipedia.org/wiki/Jensen_Huang), steering it from gaming graphics to the chips behind most AI training. He announced the [Rubin platform](https://www.reuters.com/technology/) at this week's keynote.
            - **Role:** President and CEO, [Nvidia](https://www.nvidia.com/en-us/about-nvidia/board-of-directors/jensen-huang/) (since 1993)
            - **Known for:** GPUs, CUDA, Nvidia's pivot to AI data centers
            - **Prominence:** Runs one of the world's most valuable companies
            - **Recent:** Unveiled Rubin chips; Nvidia shares rose after the event
            **In this context:** The article credits his keynote for the jump in Nvidia's stock.
            """)]
        vm.sources = [Source(url: "https://www.nvidia.com/en-us/about-nvidia/board-of-directors/jensen-huang/", title: "Jensen Huang | NVIDIA"),
                      Source(url: "https://en.wikipedia.org/wiki/Jensen_Huang", title: "Jensen Huang - Wikipedia"),
                      Source(url: "https://www.reuters.com/technology/", title: "Reuters")]

        // photo: the real one for the sample card, from Wikipedia. person:<name>|<type · identity>|<text> draws someone else.
        if let p = extra.first(where: { $0.hasPrefix("person:") }) {
            let f = p.dropFirst(7).components(separatedBy: "|")
            vm.turns = [Turn(markdown: "# \(f[0])\n_\(f[1])_\n\(f[2])")]
            vm.sources = []
            vm.contextSummary = "Safari · “\(f[0])”"
        }
        // venue: a card about a place, with its real map and pictures (Apple Maps, the pages, Wikipedia). sayit: a name to say.
        if extra.contains("venue") {
            vm.turns = [Turn(markdown: """
                # Museum of Modern Art
                _Museum · Modern and contemporary art museum in Midtown Manhattan_
                MoMA holds one of the world's largest collections of modern art, from Van Gogh's The Starry Night to contemporary design.
                - **Address:** 11 West 53rd Street, New York, NY 10019
                - **Ratings:** Google 4.6 · [Tripadvisor 4.5](https://www.tripadvisor.com/Attraction_Review-g60763-d105126) · Yelp 4.1
                - **Tickets:** $30 adults, free for children 16 and under
                - **Known for:** The Starry Night, Les Demoiselles d'Avignon, Warhol's Campbell's Soup Cans
                """)]
            vm.sources = [Source(url: "https://www.moma.org/", title: "MoMA"),
                          Source(url: "https://en.wikipedia.org/wiki/Museum_of_Modern_Art", title: "Museum of Modern Art - Wikipedia")]
            vm.contextSummary = "Safari · “MoMA”"
            let finder = PlaceFinder(), until = Date().addingTimeInterval(15), t0 = Date()
            finder.update(vm.turns[0].markdown, pool: vm.sources) { vm.debugPlace($0) }
            while vm.place?.images.isEmpty ?? true, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))   // the map's tiles
            print("place: map \(vm.place?.item != nil), \(vm.place?.images.count ?? 0) pictures after \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        }
        if extra.contains("sayit") {
            vm.turns = [Turn(markdown: """
                # Zoltán Mága
                _Person · Hungarian violinist_
                One of Hungary's best-known violinists, from a family of Romani musicians.
                - **Say it:** MAH-gah ZOHL-tahn (Hungarian: Mága Zoltán)
                - **Known for:** Concerts in more than 100 countries
                """)]
            vm.sources = []
            print("voice for Hungarian: \(Pronunciation.voice(for: "Hungarian")?.name ?? "none")")
        }
        if extra.contains("photo"), let md = vm.turns.first?.markdown {
            let finder = PhotoFinder(), until = Date().addingTimeInterval(12), t0 = Date()
            finder.update(md, known: vm.sources.map(\.url), done: true) { vm.debugPhoto($0) }
            while vm.photo == nil, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            print(vm.photo.map { "photo from \($0.page) after \(Int(Date().timeIntervalSince(t0) * 1000)) ms" } ?? "no photo")
        }

        if extra.contains("related") {
            vm.debugSuggest(extra.contains("scope:general")
                ? ["Why is Caltech in Pasadena?", "How big is the Rose Bowl stadium?", "Is Pasadena part of Los Angeles?"]
                : ["When does the Rubin platform ship?", "How much of Nvidia does Huang own?", "Who could succeed Huang at Nvidia?"])
        }
        if extra.contains("limited"), !vm.turns.isEmpty { vm.turns[0].markdown = SearchNote.add(SearchNote.wikipedia, to: vm.turns[0].markdown) }   // web search blocked
        if extra.contains("rated") { vm.debugRate(extra.contains("up") ? .up : .down, about: "Jensen Huang") }   // a thumb given, with the feedback sheet
        if extra.contains("listening") {
            vm.voice.debugShow(transcript: "Who succeeded him as CEO and when", level: 0.6)
        }
        if let scope = extra.first(where: { $0.hasPrefix("scope:") }).flatMap({ AskScope(rawValue: String($0.dropFirst(6))) }) {
            // An answer to a typed question, from the page or from the web.
            vm.debugShowScoped(question: scope == .general ? "what is pasadena?" : "how does diffusion work here?", scope: scope, markdown: scope == .general
                ? "Pasadena is a city in [Los Angeles County](https://en.wikipedia.org/wiki/Pasadena,_California), California, about 10 miles northeast of downtown LA.\n- Home to [Caltech](https://www.caltech.edu) and NASA's Jet Propulsion Laboratory\n- Hosts the Rose Parade and Rose Bowl every New Year\n- Population about 135,000"
                : "Here diffusion means a model that learns to predict future motion by gradually removing noise from a guess. The Stepper paper uses it to plan a humanoid's next movements, then runs those actions directly on the robot.")
            vm.contextSummary = "Google Chrome · “Robin Vale”"
        }
        if extra.contains("ask") {
            // A card opened with the ask shortcut, waiting for a question.
            vm.showReading(askFirst: true, ask: true)
            var c = CapturedContext(appName: "Google Chrome", hoveredWord: "Rubin")
            c.windowTitle = "Nvidia unveils Rubin at GTC"
            if extra.contains("selected") { c.selection = "Rubin platform, NVLink 6 and the Vera CPU" }
            else if !extra.contains("nothing") { c.hoveredSentence = "Huang said the Rubin platform will ship to cloud providers next year." }
            if extra.contains("nothing") { c.hoveredWord = nil }
            vm.start(context: c, client: OllamaClient(model: "none", webSearch: false))
            if extra.contains("questions") { vm.addQuestions(["When does Rubin ship to clouds?", "How is Rubin faster than Blackwell?"]) }
            vm.debugCountdown(extra.contains("counting") ? 0.45 : 0, highlight: extra.contains("second") ? 1 : 0)
            vm.contextSummary = "Google Chrome · “Rubin”"
        }
        if extra.contains("loading") {
            vm.turns = [Turn()]
            vm.sources = []
            vm.isWorking = true
            vm.status = "Searching the web…"
        }

        if extra.contains("chats") {
            // The list of previous chats, over the card or beside an almost-full one.
            CardHistory.shared.showOnly(HistorySamples.all)
            vm.restore(CardHistory.shared.cards[0], client: OllamaClient(model: "none", webSearch: false))
            vm.chatsOpen = true
            vm.chatsBeside = true
            if extra.contains("size:full") { vm.chats.highlighted = -1 }
        }
        // size:medium, size:full: the card's other two sizes.
        vm.size = extra.first { $0.hasPrefix("size:") }.flatMap { CardSize(rawValue: String($0.dropFirst(5))) } ?? .small
        let size = vm.size == .medium ? CardSizes.medium : vm.size == .full ? NSSize(width: 1368, height: 832)
            : NSSize(width: 420, height: extra.contains("venue") ? 800 : 560)
        let pad: CGFloat = 40
        // A backdrop like a page behind the card, so the material and shadow show.
        let root = ZStack {
            LinearGradient(colors: dark ? [Color(white: 0.16), Color(white: 0.10)] : [Color(white: 0.97), Color(red: 0.90, green: 0.92, blue: 0.96)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<14, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08))
                        .frame(width: [380, 420, 300, 440, 360][i % 5], height: 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(24)
            LensView(vm: vm, onClose: {})
                .frame(width: size.width, height: size.height)
                .modifier(CardChrome())
        }
        .frame(width: size.width + pad * 2, height: size.height + pad * 2)

        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: size.width + pad * 2, height: size.height + pad * 2)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = app.appearance
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        host.layoutSubtreeIfNeeded()
        if extra.contains("zoomout"), let pad = host.firstDescendant(MapMouse.Pad.self) {
            // Two notches of a mouse wheel over the map.
            for _ in 0..<2 {
                if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0),
                   let e = NSEvent(cgEvent: cg) { pad.scrollWheel(with: e) }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
        rep.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: rep)
        // Retina: redraw at 2x.
        let scaled = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 2), pixelsHigh: Int(host.bounds.height * 2),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        scaled.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: scaled)
        try? scaled.representation(using: .png, properties: [:])?.write(to: out)
        exit(0)
    }
}

/// What the window adds around the card in the app (rounded corners, shadow). The render draws it itself.
struct CardChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
    }
}

/// Sample places for `--render-smart` and `--smart-rank`.
enum SmartSamples {
    struct Sample { var name: String; var cues: SmartCues; var page: String?; var verdict: SmartVerdict?; var thinking = false; var draft: String?; var earlier: String? }

    static var all: [Sample] {
        var doc = SmartCues()
        doc.bundle = "com.google.Chrome"; doc.app = "Google Chrome"; doc.title = "Q3 launch plan - Google Docs"
        doc.url = "https://docs.google.com/document/d/x/edit"; doc.kind = .document; doc.editable = true
        doc.selection = "we was planning to launch the feature in september but because of the delays in the design review, which took more longer then expected, we now think it will be october or maybe even november depending on how QA goes"
        var paper = SmartCues()
        paper.bundle = "com.apple.Safari"; paper.app = "Safari"; paper.title = "Attention Is All You Need"
        paper.url = "https://arxiv.org/abs/1706.03762"; paper.kind = .paper
        paper.selection = "Multi-head attention allows the model to jointly attend to information from different representation subspaces at different positions."
        var web = SmartCues()
        web.bundle = "com.apple.Safari"; web.app = "Safari"; web.title = "Nvidia unveils Rubin chips at GTC"
        web.url = "https://www.theverge.com/nvidia-rubin"; web.kind = .web; web.word = "Rubin"; web.pageChars = 4200; web.sawScreen = true
        web.sentence = "Nvidia's next platform, Rubin, pairs a new GPU with the Vera CPU and ships in the second half of 2026."
        var chat = SmartCues()
        chat.bundle = "com.tinyspeck.slackmacgap"; chat.app = "Slack"; chat.title = "#launch"; chat.kind = .chat
        chat.selection = "Kann jemand bitte den Bericht bis Freitag fertig machen? Danke!"; chat.foreign = "German"
        var code = SmartCues()
        code.bundle = "com.google.Chrome"; code.app = "Google Chrome"; code.title = "File system example"
        code.url = "https://claude.ai/artifact/x"; code.kind = .web; code.editable = true
        code.selection = "def navigate(self, path: str, ptr: int ==> 0):"; code.code = "Python"
        var sum = SmartCues()
        sum.bundle = "com.apple.Notes"; sum.app = "Numbers"; sum.title = "Budget"; sum.kind = .other
        sum.selection = "1,250 x 12"
        return [
            Sample(name: "typed math", cues: web, draft: "10/4 = ?"),
            Sample(name: "typed note", cues: paper, draft: "save this to my notes with a good title"),
            Sample(name: "selected math", cues: sum),
            Sample(name: "code, editable", cues: code, page: "class Node:\n    def __iinit__(self, name: str, is_file: bool) --> None:\n        self.name = name"),
            Sample(name: "doc, own text", cues: doc, verdict: SmartVerdict(order: ["edit:spelling", "edit:tighten"], why: "Polishing a draft for the launch plan"),
                   earlier: nil),
            Sample(name: "paper, selection", cues: paper, page: "Attention Is All You Need. The dominant sequence transduction models are based on complex recurrent or convolutional neural networks…", thinking: true,
                   earlier: "Last time here: explained, 2 h ago"),
            Sample(name: "web page, pointer", cues: web, page: "Nvidia unveils Rubin chips at GTC. Nvidia's next platform, Rubin, pairs a new GPU with the Vera CPU and ships in the second half of 2026. Analysts expect…",
                   verdict: SmartVerdict(order: ["explain", "sum_view"], questions: ["How is Rubin faster than Blackwell?", "When can companies buy Rubin?"], why: "Reading tech news about Nvidia")),
            Sample(name: "chat, foreign", cues: chat, draft: nil),
        ]
    }
}

private extension NSView {
    func firstDescendant<T: NSView>(_ type: T.Type) -> T? {
        for v in subviews { if let hit = v as? T ?? v.firstDescendant(type) { return hit } }
        return nil
    }
}

import CryptoKit
import Foundation

/// `ContextLens --eval <cases.json> <out.json> <model> [runs]`: asks a model (an Ollama one, or claude-…) the lookups and underline
/// passages in the file, with the app's own prompts, and writes what it said and how long it took.
/// Answers already in <out.json> are kept and not asked again, unless the case has changed: so a Claude result is paid for once.
/// Delete a result from the file to ask again. Benchmark/score.py scores it. No screen, settings or health metrics are touched.
@MainActor
enum ModelEval {
    static func run(cases: String, out: String, model: String, runs: Int) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: cases))
        guard let set = try JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]] else { return }
        let file = URL(fileURLWithPath: out)
        let old = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any]
        var results = (old?["results"] as? [[String: Any]] ?? []).filter { $0["error"] == nil }
        func save() throws {
            try JSONSerialization.data(withJSONObject: ["model": model, "results": results],
                                       options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: file)
        }
        /// Changes when the case does.
        func fingerprint(_ c: [String: Any]) -> String {
            let asked = c.filter { !["tests", "title", "facts", "not", "rows", "want", "avoid", "subject", "must", "wrong", "logged"].contains($0.key) }   // not how it's scored
            let d = (try? JSONSerialization.data(withJSONObject: asked, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
            return SHA256.hash(data: d).prefix(4).map { String(format: "%02x", $0) }.joined()
        }
        func known(_ c: [String: Any], _ n: Int) -> Bool {
            let id = c["id"] as? String, f = fingerprint(c)
            results.removeAll { $0["id"] as? String == id && $0["case"] as? String != f }
            return results.contains { $0["id"] as? String == id && $0["run"] as? Int == n }
        }
        let all = (set["lookups"] ?? []) + (set["underlines"] ?? [])
        let todo = (0..<runs).reduce(0) { sum, n in sum + all.filter { !known($0, n) }.count }
        print("\(todo) to ask \(model), \(all.count * runs - todo) already answered")
        let prompt = PromptVersion.of(Prompt.system)   // the interaction log's lines carry it too
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        // As in the app: the card model searches the web, and Claude underlines come from TermFinder.model.
        let isClaude = model.hasPrefix("claude-"), key = AppSettings.shared.apiKey ?? ""
        // "cli:<model>" answers through the claude command line tool, on the user's subscription rather than the API key.
        let cli = model.hasPrefix("cli:") ? String(model.dropFirst(4)) : nil
        let cards: any LLMClient = if let cli { ClaudeCLIClient(model: cli) }
            else if isClaude { ClaudeClient(apiKey: key, model: model, webSearch: true) }
            else { OllamaClient(model: model, webSearch: true) }
        let termFinder: any LLMClient = isClaude ? ClaudeClient(apiKey: key, model: TermFinder.model, webSearch: false) : OllamaClient(model: model, webSearch: false)
        for n in 0..<runs {
            for c in set["lookups"] ?? [] where !known(c, n) {
                var ctx = CapturedContext()
                ctx.appName = "Safari"
                // A picture-only case gives the model the screenshot and no text, as when an app's text can't be read.
                if c["picture"] as? Bool != true {
                    ctx.hoveredWord = c["word"] as? String
                    ctx.selection = c["selection"] as? String
                    ctx.hoveredSentence = c["sentence"] as? String
                    ctx.pageText = (c["page"] ?? c["sentence"]) as? String
                    ctx.windowTitle = c["window"] as? String
                    ctx.url = c["url"] as? String
                    if let app = c["app"] as? String { ctx.appName = app }
                }
                let shot = URL(fileURLWithPath: cases).deletingLastPathComponent().appendingPathComponent("shots/\(c["id"] ?? "").jpg")
                ctx.screenshotJPEG = try? Data(contentsOf: shot)   // made by Benchmark/shots.swift
                var r: [String: Any] = ["kind": "lookup", "id": c["id"] ?? "", "run": n, "case": fingerprint(c), "prompt": prompt, "date": today]
                LatencyTrace.second = Int.random(in: 10...99_999)
                let t0 = Date()
                var text = "", urls: [String] = [], pool: [Source] = [], first = -1.0, searched = false
                do {
                    // A question of your own (from the interaction log) is asked as the card asks it.
                    let q = c["question"] as? String, general = q != nil && c["scope"] as? String == AskScope.general.rawValue
                    let content: Any = general ? Prompt.generalQuestion(q!) : Prompt.userContent(for: ctx, question: q)
                    // Speed tests: the app's read-ahead at the key press, this many ms before the lookup starts.
                    if let ms = ProcessInfo.processInfo.environment["LAT_PREFILL_MS"].flatMap(Double.init), let local = cards as? OllamaClient, !general {
                        let system = Prompt.system(at: ctx.capturedAt)
                        Task.detached { await local.prefill(system: system, messages: [["role": "user", "content": content]]) }
                        try? await Task.sleep(for: .milliseconds(ms))
                    }
                    // EVAL_WORDS=<file>: {case: search words}. EVAL_WORDS_ONLY=1 fills it in and writes no cards.
                    if let f = ProcessInfo.processInfo.environment["EVAL_WORDS"], let local = cards as? OllamaClient {
                        let u = URL(fileURLWithPath: f), id = c["id"] as? String ?? ""
                        var all = (try? JSONSerialization.jsonObject(with: Data(contentsOf: u))) as? [String: String] ?? [:]
                        if ProcessInfo.processInfo.environment["EVAL_WORDS_ONLY"] != nil {
                            if all[id] == nil {
                                all[id] = try await local.wordsOnly(system: Prompt.system(at: ctx.capturedAt), messages: [["role": "user", "content": content]])
                                try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]).write(to: u)
                            }
                            continue
                        }
                        OllamaClient.fixedWords = all[id]
                    }
                    try await cards.stream(
                        system: general ? Prompt.general : Prompt.system(at: ctx.capturedAt), messages: [["role": "user", "content": content]], overrides: [:]) { e in
                        switch e {
                        case .text(let s): text += s; if first < 0 { first = Date().timeIntervalSince(t0) }
                        case .searching: text = ""; first = -1; searched = true
                        case .citation(let u, let t): urls.append(u); if !pool.contains(where: { $0.url == u }) { pool.append(Source(url: u, title: t)) }
                        case .usage(let u): r["usage"] = ["input": u.input, "output": u.output, "searches": u.webSearches]
                        case .searchResult(let u, let t): urls.append(u); if !pool.contains(where: { $0.url == u }) { pool.append(Source(url: u, title: t)) }
                        default: break
                        }
                    }
                } catch { r["error"] = error.localizedDescription }
                // As the card shows it: links checked against the search results. The grader gets the words without the links.
                let linked = SourceLinks.resolve(text, pool: pool)
                r["linked"] = linked
                r["links"] = SourceLinks.extract(from: linked).count
                r["modelLinks"] = SourceLinks.extract(from: SourceLinks.resolve(text, pool: pool, autoLink: false)).count
                r.merge(["text": SourceLinks.plain(linked), "sources": urls, "searched": searched, "first": first, "total": Date().timeIntervalSince(t0)]) { $1 }
                results.append(r)
                try save()
            }
            for c in set["underlines"] ?? [] where cli == nil && !known(c, n) {   // underlines are a separate, fast model
                guard let page = c["text"] as? String else { continue }
                var r: [String: Any] = ["kind": "underline", "id": c["id"] ?? "", "run": n, "case": fingerprint(c), "prompt": prompt, "date": today]
                let t0 = Date()
                var terms: [[String]] = []
                let parser = TermFinder.LineParser(text: page) { terms.append([$0.text, $0.kind, $0.gloss]) }
                do {
                    try await termFinder.stream(
                        // The passages are far shorter than a page, so the app's per-page limit would rule out terms the test wants.
                        system: TermFinder.system(limit: max(12, TermFinder.limit(for: page.count))),
                        messages: [["role": "user", "content": "App: Safari\n\nVisible text:\n\"\"\"\n\(page)\n\"\"\""]],
                        overrides: ["max_tokens": 1800, "thinking": ["type": "disabled"], "output_config": ["effort": "low"]]) { e in
                        if case .text(let s) = e { parser.feed(s) }
                    }
                } catch { r["error"] = error.localizedDescription }
                parser.flush()
                r.merge(["terms": terms, "total": Date().timeIntervalSince(t0)]) { $1 }
                results.append(r)
                try save()
            }
        }
        try save()
    }
}

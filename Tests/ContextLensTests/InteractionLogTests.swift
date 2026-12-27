import Foundation
import Testing
@testable import ContextLens

@MainActor @Suite(.serialized) struct InteractionLogTests {
    struct Canned: LLMClient {
        var model = "claude-haiku-5-5"
        var events: [StreamEvent] = []
        var error: ClaudeError?
        var hangs = false
        func stream(system: String, messages: [[String: Any]], overrides: [String: Any],
                    onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
            for e in events {
                await onEvent(e)
                if case .searching = e { await ModelCall.current?.searched("rubin gpu") }
            }
            if hangs { try await Task.sleep(for: .seconds(30)) }
            if let error { throw error }
        }
    }

    func fresh(limit: Int = 50_000_000) -> InteractionLog {
        let l = InteractionLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("accha-log-\(UUID().uuidString)"), limit: limit)
        l.begin()
        return l
    }

    func lines(_ l: InteractionLog) throws -> [[String: Any]] {
        l.flush()
        return try InteractionLog.days(in: l.directory).flatMap { d in
            try Data(contentsOf: d.appendingPathComponent("log.jsonl")).split(separator: 0x0A).map {
                try #require(try JSONSerialization.jsonObject(with: $0) as? [String: Any])
            }
        }
    }

    static let picture = Data([0xFF, 0xD8, 0xFF, 1, 2, 3, 4])

    func context() -> CapturedContext {
        var c = CapturedContext(appName: "Safari")
        c.windowTitle = "Nvidia news"; c.url = "https://example.com/a"; c.selection = "Rubin"
        c.hoveredSentence = "Nvidia showed Rubin."; c.pageText = "Nvidia showed Rubin. It ships next year."
        c.screenshotJPEG = Self.picture
        return c
    }

    @Test func nothingIsWrittenBeforeTheAppStartsIt() {
        let l = InteractionLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), limit: 1000)
        l.write("event")
        l.flush()
        #expect(!FileManager.default.fileExists(atPath: l.directory.path))
    }

    @Test func aRequestIsLoggedWhole() async throws {
        let l = fresh(), ctx = context(), where_ = LogContext(ctx)
        var u = Usage(); u.input = 1000; u.output = 50
        let base = Canned(events: [.text("Let me look."), .searching, .searchResult(url: "https://nvidia.com", title: "Rubin"),
                                   .text("# Rubin\n"), .text("_product · GPU_"), .usage(u), .stopped(reason: "end_turn")])
        let client = LoggedClient(base: base, kind: "explain", context: where_, log: l)
        var shown = ""
        try await client.stream(system: Prompt.system, messages: [["role": "user", "content": Prompt.userContent(for: ctx)]]) {
            if case .text(let t) = $0 { shown += t }
        }
        #expect(shown.hasSuffix("_product · GPU_"))   // the card still gets everything
        let line = try #require(try lines(l).first)
        #expect(line["type"] as? String == "model")
        #expect(line["outcome"] as? String == "ok")
        #expect(line["response"] as? String == "# Rubin\n_product · GPU_")
        #expect(line["searchQueries"] as? [String] == ["rubin gpu"])
        #expect(line["inTok"] as? Int == 1000)
        #expect((line["totalMs"] as? Int ?? -1) >= 0)
        #expect(line["promptVersion"] as? String == PromptVersion.of(Prompt.system))
        #expect((line["settings"] as? [String: Any])?["provider"] != nil)
        #expect(((line["settings"] as? [String: Any])?["persona"] as? [String: Any])?["tone"] != nil)
        let c = try #require(line["context"] as? [String: Any])
        #expect(c["app"] as? String == "Safari")
        #expect(c["selection"] as? String == "Rubin")
        // The picture is a file, once, and not in the line.
        let shot = try #require(c["screenshot"] as? String)
        let day = try #require(InteractionLog.days(in: l.directory).first)
        #expect(try Data(contentsOf: day.appendingPathComponent(shot)) == Self.picture)
        let raw = try String(contentsOf: day.appendingPathComponent("log.jsonl"), encoding: .utf8)
        #expect(!raw.contains(Self.picture.base64EncodedString()))
        #expect(raw.contains("\"file\":\"\(shot)\""))
        #expect(try FileManager.default.contentsOfDirectory(atPath: day.path).count == 2)
        // Only this account can read it.
        for f in ["log.jsonl", shot] {
            let mode = try FileManager.default.attributesOfItem(atPath: day.appendingPathComponent(f).path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func errorsAndStopsAreLogged() async throws {
        let l = fresh()
        let bad = LoggedClient(base: Canned(error: ClaudeError(message: "Rate limited", status: 429)), kind: "edit", context: LogContext(), log: l)
        await #expect(throws: ClaudeError.self) { try await bad.stream(system: "s", messages: []) { _ in } }
        let slow = LoggedClient(base: Canned(events: [.text("Half an")], hangs: true), kind: "explain", context: LogContext(), log: l)
        let t = Task { try await slow.stream(system: "s", messages: []) { _ in } }
        try await Task.sleep(for: .milliseconds(100))
        t.cancel()
        _ = await t.result
        let all = try lines(l)
        #expect(all.count == 2)
        #expect(all[0]["outcome"] as? String == "error")
        #expect(all[0]["errorKind"] as? String == "rate_limit")
        #expect(all[0]["error"] as? String == "Rate limited")
        #expect(all[1]["outcome"] as? String == "cancelled")
        #expect(all[1]["response"] as? String == "Half an")
    }

    @Test func noSecretsInTheSettings() throws {
        let d = UserDefaults.standard, keep = d.string(forKey: "customSearchHeader")
        d.set("X-Key: secret-123", forKey: "customSearchHeader")
        defer { d.set(keep, forKey: "customSearchHeader") }
        let s = String(data: try JSONSerialization.data(withJSONObject: LogSettings.snapshot()), encoding: .utf8)!
        #expect(!s.contains("secret-123"))
        #expect(!s.lowercased().contains("apikey"))
    }

    @Test func aNoteIsKeptWhenTheCardMovesOn() async throws {
        let l = fresh(), before = InteractionLog.shared
        InteractionLog.shared = l
        defer { InteractionLog.shared = before }
        let vm = LensViewModel()
        func settle() async throws { for _ in 0..<100 where vm.isWorking || !vm.answered { try await Task.sleep(for: .milliseconds(20)) } }
        vm.begin(.explain, context: context(), client: Canned(events: [.text("# Rubin\nA platform."), .stopped(reason: "end_turn")]))
        try await settle()
        vm.rate(.up); vm.note = "dropped"; vm.closeFeedback()     // Esc
        vm.rate(.up); vm.rate(.up); vm.note = "short and right"
        vm.ask("When does it ship?")                              // a follow-up, without Return in the box first
        #expect(vm.rating == nil && !vm.feedbackOpen)
        try await settle()
        vm.rate(.down); vm.note = "no date"
        vm.logClosed(lifetimeMs: 1, pinned: false, previews: 0)   // closed, without Return
        vm.cancel()
        let mine = try lines(l).filter { $0["session"] as? String == vm.savedID.uuidString }
        let noted = mine.filter { $0["note"] != nil }
        #expect(noted.compactMap { $0["note"] as? String } == ["short and right", "no date"])
        #expect(noted.compactMap { $0["rating"] as? String } == ["up", "down"])
        // Each points at its own answer.
        let answers = mine.filter { ["explain", "follow-up"].contains($0["kind"] as? String) }.compactMap { $0["id"] as? String }
        #expect(noted.compactMap { $0["answer"] as? String } == answers)
    }

    @Test func oldestGoesFirstOverTheLimit() throws {
        let l = fresh(limit: 100_000), text = String(repeating: "x", count: 30_000), now = Date()
        for back in [3, 2, 1] { l.write("event", ["text": text], at: now.addingTimeInterval(Double(-back) * 86400)) }
        l.write("event", ["text": text, "last": true], at: now)
        l.flush()
        let days = InteractionLog.days(in: l.directory).map(\.lastPathComponent)
        #expect(days.count == 2 || days.count == 3)
        #expect(!days.contains(InteractionLog.day(now.addingTimeInterval(-3 * 86400))))
        #expect(days.last == InteractionLog.day(now))
        #expect(InteractionLog.size(of: l.directory) <= 100_000)
        // One very busy day: its pictures go, its newest lines stay.
        let one = fresh(limit: 100_000)
        for i in 0..<12 { one.write("event", ["n": i], screenshot: Data(repeating: UInt8(i), count: 20_000)) }
        #expect(try lines(one).count == 12)
        #expect(InteractionLog.size(of: one.directory) <= 100_000)
    }

    @Test func cardSignalsExportAndCases() async throws {
        let l = fresh(), before = InteractionLog.shared
        InteractionLog.shared = l
        defer { InteractionLog.shared = before }
        let vm = LensViewModel()
        vm.begin(.explain, context: context(), client: Canned(events: [.text("# Rubin\n_product · GPU_\nNvidia's platform."), .stopped(reason: "end_turn")]))
        for _ in 0..<100 where vm.isWorking || !vm.answered { try await Task.sleep(for: .milliseconds(20)) }
        #expect(vm.canRate)
        vm.rate(.up); vm.rate(.up)
        #expect(vm.rating == nil)      // the same thumb takes it back
        #expect(!vm.feedbackOpen)
        vm.rate(.down); vm.pickReason("Wrong thing")
        #expect(vm.feedbackOpen)
        vm.note = "  Rubin is the chip platform  "
        vm.sendNote()
        #expect(!vm.feedbackOpen && vm.noteSaved && vm.note.isEmpty)
        #expect(vm.rating == .down)
        vm.signals.copies += 1
        vm.logClosed(lifetimeMs: 1234, pinned: false, previews: 2)
        vm.cancel()

        let mine = try lines(l).filter { $0["session"] as? String == vm.savedID.uuidString }
        let answer = try #require(mine.first { $0["type"] as? String == "model" && $0["kind"] as? String == "explain" })
        let rating = try #require(mine.last { $0["type"] as? String == "rating" })
        #expect(rating["answer"] as? String == answer["id"] as? String)
        #expect(rating["reason"] as? String == "Wrong thing")
        #expect(rating["note"] as? String == "Rubin is the chip platform")
        let closed = try #require(mine.first { $0["type"] as? String == "card_closed" })
        #expect(closed["copies"] as? Int == 1)
        #expect(closed["previews"] as? Int == 2)
        #expect(closed["msAfterAnswer"] != nil)

        // As a benchmark case, with the picture beside it; what someone wrote in the file survives the next export.
        let out = l.directory.appendingPathComponent("cases-out")
        #expect(try LogCases.export(from: l.directory, to: out, ratedOnly: true) == 1)
        let file = out.appendingPathComponent("cases.json")
        var set = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [[String: Any]]])
        var c = try #require(set["lookups"]?.first)
        #expect(c["selection"] as? String == "Rubin")
        #expect(c["subject"] as? String == "product")
        #expect((c["logged"] as? [String: Any])?["rating"] as? String == "down")
        #expect((c["logged"] as? [String: Any])?["note"] as? String == "Rubin is the chip platform")
        let shot = out.appendingPathComponent("shots/\(c["id"] as! String).jpg")
        #expect(try Data(contentsOf: shot) == Self.picture)
        c["must"] = ["Rubin is Nvidia's GPU platform"]
        set["lookups"] = [c]
        try JSONSerialization.data(withJSONObject: set).write(to: file)
        try LogCases.export(from: l.directory, to: out, ratedOnly: true)
        set = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [[String: Any]]])
        #expect(set["lookups"]?.count == 1)
        #expect(set["lookups"]?.first?["must"] as? [String] == ["Rubin is Nvidia's GPU platform"])

        let zip = l.directory.appendingPathComponent("out.zip")
        try l.export(days: 1, to: zip)
        #expect(InteractionLog.size(of: l.directory) > 0)
        #expect(try Data(contentsOf: zip).prefix(2) == Data("PK".utf8))
        l.deleteAll()
        #expect(InteractionLog.days(in: l.directory).isEmpty)
    }
}

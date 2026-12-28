import AppKit
import CryptoKit
import Foundation

// The interaction log: what you asked Ahamingo, what it saw, what it sent to the model and what came back, so a bad answer
// can be looked into later and turned into a benchmark case (LogCases.swift). Only on this Mac, in
// `~/Library/Application Support/Context Lens/interactions/<day>/`: `log.jsonl` (one JSON object per line) and the
// screenshots it names. Folders 0700, files 0600. Off unless turned on (defaults `logInteractions`); over the size
// limit (`logLimitMB`) the oldest days go first. Never uploaded.
//
// Every line has `time`, `type` and, for one card, menu or edit, the same `session`. Types:
// - model: one request to a model. `kind` (explain, ask, follow-up, edit, scope, menu-ranker, suggest-next, …), `provider`,
//   `model`, `system`, `messages`, `response`, `outcome`, `firstTextMs`, `totalMs`, tokens, `cost`, `context` (app, window,
//   url, selection, screenshot…), `settings`, `promptVersion`, `build`
// - menu: the one-shortcut menu, with what it offered and what was picked
// - rating: feedback that was sent on an answer (`answer` is the model line's `id`): the thumb, with a `reason` for a down and a `note`
// - card_closed, edit_closed: what became of it: the signals to learn from
// - everything the health metrics record, as `event`

@MainActor
final class LogContext {
    /// The card, menu or edit this belongs to.
    let session: UUID
    /// The menu it was picked in.
    var menu: UUID?
    var fields: [String: Any] = [:]
    var screenshot: Data?

    init(session: UUID = UUID(), _ c: CapturedContext? = nil) {
        self.session = session
        if let c { read(c) }
    }

    func read(_ c: CapturedContext) {
        menu = c.logMenu
        screenshot = c.screenshotJPEG
        let all: [String: Any?] = [
            "app": c.appName, "window": c.windowTitle, "url": c.url, "selection": c.selection, "word": c.hoveredWord,
            "sentence": c.hoveredSentence, "element": c.elementText, "page": c.pageText, "entityHint": c.entityHint,
            "wordSource": c.wordSource.isEmpty ? nil : c.wordSource,
        ]
        fields.merge(all.compactMapValues { $0 }) { _, new in new }
    }
}

final class InteractionLog: @unchecked Sendable {
    /// Replaced only by the unit tests.
    nonisolated(unsafe) static var shared = InteractionLog(directory: TestRun.logFolder.appendingPathComponent("interactions", isDirectory: true))

    static let schema = 1
    static let limits = [250, 500, 1000, 5000]
    /// No string in the log is longer than this: a page can be long.
    static let maxString = 40_000

    let directory: URL
    private let queue = DispatchQueue(label: "com.jeet.ContextLens.interactions")
    /// Bytes in the folder, kept up to date on `queue`; nil until counted.
    private var bytes: Int?
    private let fixedLimit: Int?
    /// Chats deleted since launch: nothing more is written about them. Only used on `queue`.
    private var forgotten: Set<UUID> = []
    /// Only the app itself writes, from launch on: never the unit tests, renders, demos or evals.
    private var live = false

    /// `limit` (bytes): for tests, instead of the setting.
    init(directory: URL, limit: Int? = nil) {
        self.directory = directory
        fixedLimit = limit
    }

    func begin() { live = true }

    static var isOn: Bool { UserDefaults.standard.bool(forKey: "logInteractions") }
    static var limitMB: Int { UserDefaults.standard.object(forKey: "logLimitMB") as? Int ?? 1000 }
    var enabled: Bool { live && (fixedLimit != nil || Self.isOn) && !Metrics.paused }
    private var limit: Int { fixedLimit ?? Self.limitMB * 1_000_000 }

    // MARK: Writing

    /// Adds one line. Safe from any thread; the work happens off the caller's.
    func write(_ type: String, _ fields: [String: Any] = [:], session: UUID? = nil, screenshot: Data? = nil, at date: Date = Date()) {
        guard enabled else { return }
        let box = Box(fields)
        queue.async { [self] in
            if let session, forgotten.contains(session) { return }
            let day = directory.appendingPathComponent(Self.day(date), isDirectory: true)
            makeFolder(day)
            var line = Self.clean(box.value) { self.keep($0, in: day) } as? [String: Any] ?? [:]
            line["type"] = type
            line["time"] = Self.stamp(date)
            line["v"] = Self.schema
            if let session { line["session"] = session.uuidString }
            if let screenshot {
                var context = line["context"] as? [String: Any] ?? [:]
                context["screenshot"] = keep(screenshot, in: day)
                line["context"] = context
            }
            guard JSONSerialization.isValidJSONObject(line),
                  var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes]) else {
                lensLog.error("interaction log: couldn't encode a \(type, privacy: .public) line")
                return
            }
            data.append(0x0A)
            if bytes == nil { bytes = Self.size(of: directory) }
            append(data, to: day.appendingPathComponent("log.jsonl"))
            bytes! += data.count
            if bytes! > limit { trim() }
        }
    }

    /// With what was on screen: `context` gets the app, window, selection and screenshot.
    @MainActor
    func write(_ type: String, _ fields: [String: Any] = [:], in c: LogContext) {
        guard enabled else { return }
        var f = fields
        f["context"] = c.fields
        if let m = c.menu { f["menu"] = m.uuidString }
        write(type, f, session: c.session, screenshot: c.screenshot)
    }

    private func makeFolder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func append(_ data: Data, to file: URL) {
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        do {
            let h = try FileHandle(forWritingTo: file)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: data)
        } catch {
            lensLog.error("interaction log: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Saves a picture once a day, named by its content, and returns its file name.
    private func keep(_ jpeg: Data, in day: URL) -> String {
        let name = SHA256.hash(data: jpeg).prefix(8).map { String(format: "%02x", $0) }.joined() + ".jpg"
        let file = day.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: file.path),
           FileManager.default.createFile(atPath: file.path, contents: jpeg, attributes: [.posixPermissions: 0o600]) {
            bytes? += jpeg.count
        }
        return name
    }

    /// Ready for JSON: base64 pictures become files, very long text is cut, anything JSON can't hold becomes text.
    static func clean(_ v: Any, picture: (Data) -> String) -> Any {
        switch v {
        case let d as [String: Any]:
            if d["type"] as? String == "base64", let s = d["data"] as? String, let data = Data(base64Encoded: s) {
                return ["type": "file", "file": picture(data)]
            }
            return d.mapValues { clean($0, picture: picture) }
        case let a as [Any]: return a.map { clean($0, picture: picture) }
        case let s as String:
            return s.count > maxString ? s.prefix(maxString) + "… [\(s.count - maxString) more characters]" : s
        case let n as NSNumber:
            return n.doubleValue.isFinite ? n : "\(n)"
        case is NSNull: return v
        default: return "\(v)"
        }
    }

    // MARK: Size

    /// Deletes the oldest days until there's room; then today's oldest pictures, and last the older half of today's lines.
    private func trim() {
        let fm = FileManager.default, goal = limit * 9 / 10
        var left = Self.size(of: directory)
        var days = Self.days(in: directory)
        while left > goal, days.count > 1 {
            let old = days.removeFirst()
            left -= Self.size(of: old)
            try? fm.removeItem(at: old)
        }
        if left > goal, let today = days.first {
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            let shots = ((try? fm.contentsOfDirectory(at: today, includingPropertiesForKeys: keys)) ?? [])
                .filter { $0.pathExtension == "jpg" }
                .map { ($0, (try? $0.resourceValues(forKeys: Set(keys)))) }
                .sorted { ($0.1?.contentModificationDate ?? .distantPast) < ($1.1?.contentModificationDate ?? .distantPast) }
            for (url, v) in shots where left > goal {
                left -= v?.fileSize ?? 0
                try? fm.removeItem(at: url)
            }
            let file = today.appendingPathComponent("log.jsonl")
            if left > goal, let data = try? Data(contentsOf: file) {
                let lines = data.split(separator: 0x0A)
                let kept = lines.suffix(lines.count / 2).reduce(into: Data()) { $0 += $1 + [0x0A] }
                try? kept.write(to: file)   // in place, so it stays 0600
            }
        }
        bytes = Self.size(of: directory)
        lensLog.notice("interaction log: trimmed to \(self.bytes ?? 0) bytes")
    }

    static func size(of dir: URL) -> Int {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return e.reduce(0) { $0 + ((try? ($1 as? URL)?.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    /// The day folders, oldest first.
    static func days(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.range(of: #"^\d{4}-\d\d-\d\d$"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: Reading

    /// Waits for what's been logged to be on disk.
    func flush() { queue.sync {} }

    struct Summary: Equatable { var bytes = 0, lines = 0; var first: String? }

    func summary() -> Summary {
        flush()
        let days = Self.days(in: directory)
        let lines = days.reduce(0) { n, d in
            n + ((try? Data(contentsOf: d.appendingPathComponent("log.jsonl")))?.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) } ?? 0)
        }
        return Summary(bytes: Self.size(of: directory), lines: lines, first: days.first?.lastPathComponent)
    }

    /// Takes out everything about a deleted chat: its own lines, the menu it was picked in, later menus that offered to
    /// continue it, and the pictures no other line uses. Works in the background, also when the log is off now.
    func forget(_ session: UUID, title: String? = nil) {
        guard live || fixedLimit != nil else { return }
        queue.async { [self] in
            forgotten.insert(session)
            var ids = [session.uuidString]
            let files = Self.days(in: directory).map { $0.appendingPathComponent("log.jsonl") }
            for file in files {
                for line in Self.lines(file) where Self.has(line, ids[0]) {
                    guard let o = Self.object(line), o["session"] as? String == ids[0], let m = o["menu"] as? String else { continue }
                    if !ids.contains(m) { ids.append(m) }
                }
            }
            forgotten.formUnion(ids.compactMap(UUID.init(uuidString:)))
            for file in files { strike(file, ids, title) }
            bytes = nil
        }
    }

    private func strike(_ file: URL, _ ids: [String], _ title: String?) {
        let all = Self.lines(file)
        // How a menu names an earlier chat (SmartAction.hint and SmartRanker.prompt).
        let quoted = title.map { "\"\($0.prefix(60))" + ($0.count <= 60 ? "\"" : "") }
        let kept = all.filter { line in
            let named = quoted != nil && (Self.has(line, "earlier lookup") || Self.has(line, "recent lookups"))
            guard named || ids.contains(where: { Self.has(line, $0) }), let o = Self.object(line) else { return true }
            if let s = o["session"] as? String, ids.contains(s) { return false }
            guard named, let quoted, o["type"] as? String == "menu" || o["kind"] as? String == "menu-ranker" else { return true }
            return !Self.strings(o).contains { $0.contains(quoted) }
        }
        guard kept.count < all.count else { return }
        var left = Data()
        for l in kept { left += l; left.append(0x0A) }
        do {
            try left.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            lensLog.error("interaction log: couldn't forget a chat: \(error.localizedDescription, privacy: .public)")
            return
        }
        let day = file.deletingLastPathComponent(), pictures = Self.pictures(all).subtracting(Self.pictures(kept))
        for p in pictures { try? FileManager.default.removeItem(at: day.appendingPathComponent(p)) }
    }

    private static func lines(_ file: URL) -> [Data] {
        ((try? Data(contentsOf: file)) ?? Data()).split(separator: 0x0A).map { Data($0) }
    }
    private static func has(_ line: Data, _ s: String) -> Bool { line.range(of: Data(s.utf8)) != nil }
    private static func object(_ line: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] }
    private static func strings(_ v: Any) -> [String] {
        switch v {
        case let s as String: [s]
        case let a as [Any]: a.flatMap(strings)
        case let d as [String: Any]: d.values.flatMap(strings)
        default: []
        }
    }
    /// The names of the pictures these lines use.
    private static func pictures(_ lines: [Data]) -> Set<String> {
        var out: Set<String> = []
        for l in lines { for m in String(decoding: l, as: UTF8.self).matches(of: #/"([0-9a-f]{16}\.jpg)"/#) { out.insert(String(m.1)) } }
        return out
    }

    /// `forgetting`: chats that were deleted with it, so one still open doesn't write there again.
    func deleteAll(forgetting ids: [UUID] = []) {
        queue.sync {
            forgotten.formUnion(ids)
            for d in Self.days(in: directory) { try? FileManager.default.removeItem(at: d) }
            bytes = nil
        }
    }

    /// Zips the last `days` days (nil: all of it), with a note on what the fields mean.
    func export(days n: Int?, to zip: URL) throws {
        flush()
        let fm = FileManager.default
        let all = Self.days(in: directory)
        let since = n.flatMap { Calendar.current.date(byAdding: .day, value: 1 - $0, to: Date()) }.map(Self.day) ?? ""
        let picked = all.filter { $0.lastPathComponent >= since }
        guard !picked.isEmpty else { throw LogError(message: "Nothing was logged in that time.") }
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = temp.appendingPathComponent("accha-log", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        for d in picked { try fm.copyItem(at: d, to: folder.appendingPathComponent(d.lastPathComponent)) }
        try Self.readme.write(to: folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        try? fm.removeItem(at: zip)   // the save panel already asked about replacing it
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--keepParent", folder.path, zip.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw LogError(message: "Couldn't write the zip file.") }
    }

    static let readme = """
        Ahamingo's interaction log. It holds text and pictures from your screen: look through it before sharing it.

        One folder per day. log.jsonl has one JSON object per line, and the .jpg files are the screenshots it names.
        Lines with the same "session" belong to one card, menu or edit; "menu" names the menu it was picked in.

        model         one request to a model: what was on screen (context), the settings, the prompt, the answer, timings, cost
        menu          the shortcut menu: what it offered and what was picked
        rating        thumbs up or down; "answer" is the "id" of the model line it's about,
                      with the reason picked and any note typed; the last line for an answer counts
        card_closed   what became of a card: rating, copies, sources opened, follow-ups, how long it stayed open
        edit_closed   what became of an edit: replaced, copied or cancelled, and the text that was used
        event         everything else, such as page previews, launches and crashes

        "promptVersion" changes when the prompt's wording does, and "build" is the version of Ahamingo.
        """

    // MARK: Bits

    static func day(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    static func stamp(_ d: Date) -> String {
        d.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon).locale(Locale(identifier: "en_US_POSIX")))
    }

    private struct Box: @unchecked Sendable { let value: [String: Any]; init(_ v: [String: Any]) { value = v } }
}

struct LogError: LocalizedError { let message: String; var errorDescription: String? { message } }

// MARK: - What an answer was made with

enum LogSettings {
    /// Version, commit and branch, written into Info.plist by build.sh.
    static let build: String = {
        let i = Bundle.main.infoDictionary
        return [i?["CFBundleShortVersionString"], i?["AcchaBuild"]].compactMap { $0 as? String }.joined(separator: " ")
    }()

    /// The settings that change what Ahamingo answers. Picked one by one: search API keys and headers must never land here.
    @MainActor
    static func snapshot() -> [String: Any] {
        let s = AppSettings.shared, d = UserDefaults.standard
        var out: [String: Any] = [
            "provider": s.provider.rawValue, "model": s.model, "localModel": s.localModel, "editModel": s.editModel,
            "webSearch": s.webSearch, "searchProvider": SearchProvider.current.rawValue, "screenshot": s.includeScreenshot,
            "smartMenu": SmartSettings.enabled, "smartRanker": SmartSettings.ranker, "smartAsk": SmartSettings.when,
            "smartScreenshot": SmartSettings.screenshot,
            "cardOpening": CardOpening.current.rawValue, "linkOpening": s.linkOpening.rawValue,
            "suggestFollowUps": FollowUps.enabled, "personPhotos": PersonPhotos.enabled, "placeExtras": Places.enabled,
            "saveCards": CardHistory.enabled,
        ]
        if let p = try? JSONEncoder().encode(PersonaStore.active), let o = try? JSONSerialization.jsonObject(with: p) { out["persona"] = o }
        return out
    }
}

enum PromptVersion {
    /// Changes with the prompt's wording, not with the date in it. The benchmark's results carry the same one.
    static func of(_ system: String) -> String {
        // A card's prompt ends with the persona's line, which is in the settings: leave it out.
        let base = [Prompt.system, Prompt.general].first { system.hasPrefix($0) } ?? system
        let undated = base.replacingOccurrences(of: #"Today is [^\n]*? where the user is \([^)]*\)\."#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\d{4}-\d\d-\d\d"#, with: "", options: .regularExpression)
        return SHA256.hash(data: Data(undated.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Requests to a model

/// Passes everything through to another client and logs the request and its answer.
struct LoggedClient: LLMClient {
    let base: any LLMClient
    let kind: String
    let context: LogContext
    var extra: [String: Any] = [:]
    var log = InteractionLog.shared
    /// Told the log's id for this answer, so a rating can point at it.
    var onStart: (@MainActor (UUID) -> Void)?
    var model: String { base.model }

    func stream(system: String, messages: [[String: Any]], overrides: [String: Any],
                onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
        guard log.enabled else {
            return try await base.stream(system: system, messages: messages, overrides: overrides, onEvent: onEvent)
        }
        let call = await ModelCall()
        await onStart?(call.id)
        // Settings as they were when it was asked.
        let settings = await LogSettings.snapshot()
        var fields: [String: Any] = [
            "kind": kind, "provider": base is ClaudeClient ? "claude" : "local", "model": base.model, "system": system,
            "messages": messages, "overrides": overrides, "settings": settings,
            "promptVersion": PromptVersion.of(system), "build": LogSettings.build,
        ]
        fields.merge(extra) { _, new in new }
        do {
            try await ModelCall.$current.withValue(call) {
                try await base.stream(system: system, messages: messages, overrides: overrides) { e in
                    call.take(e)
                    onEvent(e)
                }
            }
            // A stopped stream can also just end.
            await finish(call, fields, outcome: Task.isCancelled ? "cancelled" : nil)
        } catch {
            let stopped = error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
            if !stopped {
                fields["error"] = error.localizedDescription
                fields["errorKind"] = ClaudeError.kind(of: error)
                if let s = (error as? ClaudeError)?.status { fields["status"] = s }
            }
            await finish(call, fields, outcome: stopped ? "cancelled" : "error")
            throw error
        }
    }

    @MainActor
    private func finish(_ call: ModelCall, _ fields: [String: Any], outcome: String?) {
        var f = fields
        f.merge(call.fields(model: base.model)) { _, new in new }
        if let outcome { f["outcome"] = outcome }
        log.write("model", f, in: context)
    }
}

extension LLMClient {
    func logged(_ kind: String, _ context: LogContext, _ extra: [String: Any] = [:], onStart: (@MainActor (UUID) -> Void)? = nil) -> any LLMClient {
        LoggedClient(base: self, kind: kind, context: context, extra: extra, onStart: onStart)
    }
}

/// What one request did, gathered as it streams.
@MainActor
final class ModelCall {
    /// The request being answered, for what the clients do on their own (searches).
    @TaskLocal static var current: ModelCall?

    nonisolated let id = UUID()
    private let started = Date()
    private var response = "", preamble = "", stopReason = ""
    private var firstTextMs = -1, firstSearchMs = -1
    private var usage = Usage()
    private var results: [[String: String]] = [], cited: [String] = []
    private var queries: [String] = []
    private var found: String?
    private var steps: [String] = [], pagesRead: [String] = []

    init() {}

    private var ms: Int { Int(Date().timeIntervalSince(started) * 1000) }

    func take(_ e: StreamEvent) {
        switch e {
        case .text(let t):
            if firstTextMs < 0, !t.trimmed.isEmpty { firstTextMs = ms }
            response += t
        case .searching:
            // As on the card: text before a search isn't the answer.
            if firstSearchMs < 0 { firstSearchMs = ms }
            preamble += response
            response = ""
            firstTextMs = -1
        case .searchResult(let url, let title): results.append(["url": url, "title": title])
        case .citation(let url, _): if !cited.contains(url) { cited.append(url) }
        case .quote: break   // the results text is logged with the search
        case .step(let s), .notice(let s): steps.append(s)
        case .stopped(let r): stopReason = r
        case .usage(let u): usage = u
        }
    }

    /// The words a search was made with, and for a local model the results text added to its prompt.
    func searched(_ query: String, results text: String? = nil) {
        queries.append(query)
        if let text { found = text }
    }

    /// A page a local model opened by itself, and what of it went into the prompt (the whole prompt text is `searchText`).
    func read(_ url: String, text: String) { pagesRead.append(url) }

    /// The results text as it finally went to the model, after any extra steps.
    func gave(_ text: String) { found = text }

    func fields(model: String) -> [String: Any] {
        var f: [String: Any] = [
            "id": id.uuidString, "response": response, "stopReason": stopReason, "firstTextMs": firstTextMs, "totalMs": ms,
            "outcome": stopReason == "refusal" ? "refusal" : response.trimmed.isEmpty ? "empty" : stopReason == "max_tokens" ? "max_tokens" : "ok",
            "cost": Pricing.cost(model: model, usage: usage),
        ]
        f.merge(usage.fields) { _, new in new }
        if !preamble.isEmpty { f["preamble"] = preamble }
        if firstSearchMs >= 0 { f["firstSearchMs"] = firstSearchMs }
        if !queries.isEmpty { f["searchQueries"] = queries }
        if !results.isEmpty { f["searchResults"] = results }
        if let found { f["searchText"] = found }
        if !cited.isEmpty { f["cited"] = cited }
        if !steps.isEmpty { f["steps"] = steps }
        if !pagesRead.isEmpty { f["pagesRead"] = pagesRead }
        return f
    }
}

// MARK: - What you did with an answer

/// Everything that says whether a card helped, summed up when it closes.
struct AnswerSignals {
    var copies = 0, sourcesOpened = 0, previews = 0, suggestionsPicked = 0, switchedScope = 0, readAloud = 0
    var ratings: [String] = []
    /// When the last answer was done, to see how long it was looked at.
    var answeredAt: Date?

    var fields: [String: Any] {
        var f: [String: Any] = ["copies": copies, "sourcesOpened": sourcesOpened, "previews": previews,
                                "suggestionsPicked": suggestionsPicked, "switchedScope": switchedScope, "readAloud": readAloud]
        if !ratings.isEmpty { f["ratings"] = ratings }
        if let answeredAt { f["msAfterAnswer"] = Int(Date().timeIntervalSince(answeredAt) * 1000) }
        return f
    }
}

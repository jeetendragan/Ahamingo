import Foundation

/// Which web engines our own SearXNG asks. Public engines turn away a Mac that searches a lot, so each search asks two of
/// them, taking turns, and one that says no is left alone: half an hour at first, then twice as long each time it says no
/// again, up to six hours. That's remembered across launches. Nothing here tries to get past a refusal.
final class SearchEngines: @unchecked Sendable {
    /// The ones that answer SearXNG with good results. Brave, Qwant and Yep refuse it, and Bing often answers with pages
    /// about something else.
    static let pool = ["duckduckgo", "google cse", "yahoo"]
    /// (What a pretend server says isn't remembered.)
    static let shared = SearchEngines(defaults: ProcessInfo.processInfo.environment["AHAMINGO_SEARCH"] == nil ? .standard : nil)

    struct Rest: Codable, Equatable { var until: Date; var strikes: Int }

    private let lock = NSLock()
    private let defaults: UserDefaults?
    private let now: () -> Date
    private var rests: [String: Rest]
    private var turn = 0
    private static let key = "searchEngineRests"

    init(defaults: UserDefaults?, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        rests = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Rest].self, from: $0) } ?? [:]
    }

    /// The next engines to ask, without the resting ones and those already asked.
    func next(_ count: Int = 2, after asked: [String] = []) -> [String] {
        lock.withLock {
            let t = now(), n = Self.pool.count
            let order = (0..<n).map { Self.pool[($0 + turn) % n] }
            if asked.isEmpty { turn = (turn + 1) % n }
            return Array(order.filter { e in !asked.contains(e) && (rests[e]?.until ?? .distantPast) <= t }.prefix(count))
        }
    }

    /// When the first of them may be asked again, if all are resting.
    var backAt: Date? {
        lock.withLock {
            let t = now(), until = Self.pool.map { rests[$0]?.until ?? .distantPast }
            return until.allSatisfy { $0 > t } ? until.min() : nil
        }
    }

    func answered(_ engine: String) {
        lock.withLock {
            guard rests[engine] != nil else { return }
            rests[engine] = nil
            save()
        }
    }

    /// `why` is SearXNG's word for it: "CAPTCHA", "too many requests", "access denied", "timeout"…, with "Suspended: " in
    /// front when SearXNG didn't ask because of an earlier one.
    func failed(_ engine: String, why: String) {
        lock.withLock {
            guard Self.pool.contains(engine) else { return }
            let w = why.lowercased(), old = rests[engine]?.strikes ?? 0
            let refused = ["captcha", "too many", "denied"].contains { w.contains($0) }
            let minutes: Double, strikes: Int
            if refused, !w.hasPrefix("suspended") {
                strikes = old + 1
                minutes = min(360, 30 * pow(2, Double(min(strikes, 10) - 1)))
            } else {
                strikes = old
                minutes = refused ? 10 : 2   // a slow answer or a lost connection isn't a no
            }
            rests[engine] = Rest(until: now().addingTimeInterval(minutes * 60), strikes: strikes)
            save()
            lensLog.notice("search: \(engine, privacy: .public) said \(why, privacy: .public), resting it \(Int(minutes)) min")
        }
    }

    private func save() { defaults?.set(try? JSONEncoder().encode(rests), forKey: Self.key) }

    /// Asks two engines, then the ones left if those had nothing. `ask` gets the engines' names and returns SearXNG's answer.
    func search(_ ask: ([String]) async throws -> Any) async throws -> [SearchHit] {
        var asked: [String] = []
        while true {
            let engines = next(after: asked)
            guard !engines.isEmpty else { break }
            asked += engines
            let json = try await ask(engines)
            let d = json as? [String: Any] ?? [:]
            let down = (d["unresponsive_engines"] as? [[Any]] ?? []).compactMap { u -> (String, String)? in
                guard let name = u.first as? String else { return nil }
                return (name, u.count > 1 ? "\(u[1])" : "error")
            }
            for (name, why) in down { failed(name, why: why) }
            let gave = Set((d["results"] as? [[String: Any]] ?? []).flatMap { $0["engines"] as? [String] ?? [] })
            for e in engines where gave.contains(e) && !down.contains(where: { $0.0 == e }) { answered(e) }
            guard let hits = SearchResults.find(in: json) else {
                throw ClaudeError(message: "It answered, but there was no list of results with titles and links in it.")
            }
            if !hits.isEmpty { return Array(hits.prefix(5)) }
            // They answered and found nothing: the words are the problem, and asking everyone else won't help.
            if !engines.contains(where: { e in down.contains { $0.0 == e } }) { return [] }
        }
        throw SearchLimited(until: backAt)
    }
}

/// Every engine said no, or is still resting after one.
struct SearchLimited: LocalizedError {
    var until: Date?
    var errorDescription: String? {
        "The search engines are limiting this Mac right now."
            + (until.map { " Ahamingo asks them again at \($0.formatted(date: .omitted, time: .shortened))." } ?? "")
    }
}

/// The line on an answer that the web search couldn't back. The card shows it above the answer; it's kept at the end of the
/// text, so copies and saved cards have it too.
enum SearchNote {
    static let wikipedia = "Web search is limited right now, so this was only checked against Wikipedia."
    static let nothing = "Web search is limited right now, so this wasn't checked against the web."

    static func add(_ note: String, to markdown: String) -> String { markdown + "\n\n_\(note)_" }

    static func split(_ markdown: String) -> (note: String?, body: String) {
        for n in [wikipedia, nothing] {
            if let r = markdown.range(of: "\n\n_\(n)_") { return (n, markdown.replacingCharacters(in: r, with: "")) }
        }
        return (nil, markdown)
    }
}

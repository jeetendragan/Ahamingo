import AppKit
import SwiftUI

// Web search for open source models, which have none of their own. (Claude searches by itself.)

struct SearchHit {
    let title: String
    let url: String
    let text: String
    /// Found by Wikipedia because the chosen search didn't work.
    var fallback = false
    /// When the page was published, if the search service says so (Freshness also reads it from the text).
    var published: Date?
}

/// Recent results by provider and words, so a follow-up, a repeated lookup or the ratings search on a card opened
/// again doesn't search the same words twice (searches take 0.3 s to 3 s, and public engines block a Mac that searches
/// too often). In memory only, for 30 minutes, since results go stale; news moves faster than that only rarely.
/// Speed tests (LAT_SEARCH_CACHE=<file>) keep them on disk for good, so runs compare the same results.
enum SearchCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [String: (hits: [SearchHit], at: Date)] = [:]
    nonisolated(unsafe) private static var loaded = false
    private static let file = ProcessInfo.processInfo.environment["LAT_SEARCH_CACHE"].map { URL(fileURLWithPath: $0) }
    static let lifetime: TimeInterval = 30 * 60
    nonisolated(unsafe) private static var restUntil: [SearchProvider: Date] = [:]
    static func rest(_ p: SearchProvider) { lock.withLock { restUntil[p] = Date().addingTimeInterval(10 * 60) } }
    static func resting(_ p: SearchProvider) -> Bool { lock.withLock { (restUntil[p] ?? .distantPast) > Date() } }

    private static func key(_ p: SearchProvider, _ q: String) -> String {
        p.rawValue + "|" + q.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func hits(_ p: SearchProvider, _ q: String) -> [SearchHit]? {
        lock.withLock {
            loadOnce()
            guard let k = kept[key(p, q)], file != nil || Date().timeIntervalSince(k.at) < lifetime else { return nil }
            return k.hits
        }
    }

    static func keep(_ hits: [SearchHit], _ p: SearchProvider, _ q: String) {
        lock.withLock {
            kept[key(p, q)] = (hits, Date())
            if file == nil, kept.count > 200 {   // the oldest go first
                for (k, _) in kept.sorted(by: { $0.value.at < $1.value.at }).prefix(kept.count - 200) { kept[k] = nil }
            }
            save()
        }
    }

    private static func loadOnce() {
        guard !loaded, let file else { return }
        loaded = true
        let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: [[String: String]]] ?? [:]
        for (k, v) in d { kept[k] = (v.map { SearchHit(title: $0["title"] ?? "", url: $0["url"] ?? "", text: $0["text"] ?? "") }, Date()) }
    }

    private static func save() {
        guard let file else { return }
        let d = kept.mapValues { $0.hits.map { ["title": $0.title, "url": $0.url, "text": $0.text] } }
        try? JSONSerialization.data(withJSONObject: d).write(to: file, options: .atomic)
    }
}

/// Where open source models search, chosen in Settings › AI.
enum SearchProvider: String, CaseIterable, Identifiable {
    case wikipedia, searxng, tavily, brave, exa, custom
    var id: String { rawValue }

    static var current: SearchProvider {
        // Tests once got the person's own search blocked, twice. They search Wikipedia unless told otherwise: with
        // `-searchProvider searxng`, saved results (LAT_SEARCH_CACHE) or a pretend server (AHAMINGO_SEARCH).
        if TestRun.active, UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["searchProvider"] == nil,
           !["LAT_SEARCH_CACHE", "AHAMINGO_SEARCH"].contains(where: { ProcessInfo.processInfo.environment[$0] != nil }) { return .wikipedia }
        return SearchProvider(rawValue: UserDefaults.standard.string(forKey: "searchProvider") ?? "") ?? (SearXNG.isInstalled ? .searxng : .wikipedia)
    }

    var label: String {
        switch self {
        case .wikipedia: "Wikipedia (no setup)"
        case .searxng: "SearXNG (free, your own server)"
        case .tavily: "Tavily"
        case .brave: "Brave Search"
        case .exa: "Exa"
        case .custom: "Another search API…"
        }
    }

    var keyPage: URL? {
        switch self {
        case .tavily: URL(string: "https://app.tavily.com")
        case .brave: URL(string: "https://api-dashboard.search.brave.com/app/keys")
        case .exa: URL(string: "https://dashboard.exa.ai/api-keys")
        default: nil
        }
    }

    /// Settings › "Use Tavily when web search is limited" (defaults `searchBackup`), off unless turned on: the search words go to Tavily then.
    static var backupOn: Bool { UserDefaults.standard.bool(forKey: "searchBackup") }

    /// Searches, falling back to Wikipedia when the service is down, refuses, or finds nothing.
    func hits(for query: String) async -> [SearchHit] { await look(for: query).hits }

    /// `limited`: the web search itself didn't work, whatever Wikipedia then found.
    func look(for query: String) async -> (hits: [SearchHit], limited: Bool) {
        if let known = SearchCache.hits(self, query) { return (known, false) }
        // A provider that just answered with nothing because its engines refuse us is skipped for a while, rather than
        // waiting for it again on every search.
        var limited = self != .wikipedia && SearchCache.resting(self)
        if !limited {
            do {
                let found = try await search(query)
                if !found.isEmpty { SearchCache.keep(found, self, query); return (found, false) }
                limited = SearchCache.resting(self)
            } catch {
                limited = true
                lensLog.notice("search: \(rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard self != .wikipedia else { return ([], limited) }
        if limited, Self.backupOn, self != .tavily, let found = try? await SearchProvider.tavily.search(query), !found.isEmpty {
            SearchCache.keep(found, self, query)
            return (found, false)
        }
        return (((try? await Wikipedia.search(query)) ?? []).map { var h = $0; h.fallback = true; return h }, limited)
    }

    func search(_ query: String) async throws -> [SearchHit] {
        let query = query.trimmed
        guard !query.isEmpty else { return [] }
        if self == .wikipedia { return try await Wikipedia.search(query) }
        if self == .searxng {
            await SearXNG.ensureRunning()
            // Our own copy: we choose the engines. Someone's own server keeps its settings.
            if SearXNG.isOurs { return try await SearchEngines.shared.search { try await answer(to: query, engines: $0) } }
        }
        let json = try await answer(to: query)
        // SearXNG says so when its engines time out or are blocked ("too many requests"): rest it if nothing came back.
        if self == .searxng, let d = json as? [String: Any], (d["results"] as? [Any])?.isEmpty ?? true,
           let down = d["unresponsive_engines"] as? [Any], !down.isEmpty {
            SearchCache.rest(self)
            lensLog.notice("search: searxng engines not answering (\(down.count)), using Wikipedia for 10 minutes")
        }
        guard let hits = SearchResults.find(in: json) else {
            throw ClaudeError(message: "It answered, but there was no list of results with titles and links in it.")
        }
        return Array(hits.prefix(5))
    }

    private func answer(to query: String, engines: [String] = []) async throws -> Any {
        let (data, response) = try await URLSession.shared.data(for: request(query, engines: engines))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ClaudeError(message: Self.explain(status, self), status: status) }
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw ClaudeError(message: "The answer wasn't JSON, so there's nothing Ahamingo can read.")
        }
        return json
    }

    private static func explain(_ status: Int, _ p: SearchProvider) -> String {
        switch status {
        case 401: "It refused the API key."
        case 403 where p == .searxng: "SearXNG refused. Add json to search › formats in its settings.yml."
        case 403: "It refused the request (403). Check the API key."
        case 402, 432, 433: "The account is out of credits."
        case 429: "Too many searches for now. Try again later."
        default: "It answered with error \(status)."
        }
    }

    private func request(_ query: String, engines: [String] = []) throws -> URLRequest {
        let key = SearchKeys.get(self)
        func make(_ url: String, headers: [String: String] = [:], json: [String: Any]? = nil) throws -> URLRequest {
            guard let u = URL(string: url) else { throw ClaudeError(message: "That address doesn't look right.") }
            var r = URLRequest(url: u, timeoutInterval: 8)
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
            if let json {
                r.httpMethod = "POST"
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                r.httpBody = try JSONSerialization.data(withJSONObject: json)
            }
            return r
        }
        let q = Self.encode(query)
        switch self {
        case .wikipedia: throw ClaudeError(message: "")   // has its own request
        case .searxng: return try make("\(SearXNG.address)/search?q=\(q)&format=json" + (engines.isEmpty ? "" : "&engines=" + engines.map(Self.encode).joined(separator: ",")))
        case .tavily:
            return try make("https://api.tavily.com/search",
                            headers: key.isEmpty ? ["X-Tavily-Access-Mode": "keyless"] : ["Authorization": "Bearer \(key)"],
                            json: ["query": query, "max_results": 5])
        case .brave:
            guard !key.isEmpty else { throw ClaudeError(message: "Add your Brave API key first.") }
            return try make("https://api.search.brave.com/res/v1/web/search?q=\(q)&count=5", headers: ["X-Subscription-Token": key])
        case .exa:
            guard !key.isEmpty else { throw ClaudeError(message: "Add your Exa API key first.") }
            return try make("https://api.exa.ai/search", headers: ["x-api-key": key],
                            json: ["query": query, "numResults": 5, "contents": ["highlights": true]])
        case .custom:
            return try Self.customRequest(query: query, key: key, settings: CustomSearch())
        }
    }

    /// Builds a request from what the user typed: {query} and {key} are filled in wherever they appear.
    static func customRequest(query: String, key: String, settings c: CustomSearch) throws -> URLRequest {
        guard (c.url + c.body).contains("{query}") else { throw ClaudeError(message: "Put {query} where the search words go.") }
        let filled = c.url.trimmed.replacingOccurrences(of: "{query}", with: encode(query)).replacingOccurrences(of: "{key}", with: encode(key))
        guard let u = URL(string: filled), let scheme = u.scheme?.lowercased(), let host = u.host?.lowercased() else {
            throw ClaudeError(message: "That address doesn't look right. It should start with https://.")
        }
        // The key and the search words would travel unencrypted.
        guard scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)) else {
            throw ClaudeError(message: "Use an https:// address. Plain http:// only works for a server on this Mac.")
        }
        var r = URLRequest(url: u, timeoutInterval: 8)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let name = c.header.trimmed
        if !name.isEmpty, !key.isEmpty { r.setValue(key, forHTTPHeaderField: name) }
        if !c.body.trimmed.isEmpty {
            func inJSON(_ s: String) -> String {
                let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data()
                return String(String(decoding: d, as: UTF8.self).dropFirst(2).dropLast(2))   // ["…"] → …
            }
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(c.body.replacingOccurrences(of: "{query}", with: inJSON(query))
                .replacingOccurrences(of: "{key}", with: inJSON(key)).utf8)
        }
        return r
    }

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.intersection(.init(charactersIn: "a"..."z").union(.init(charactersIn: "A"..."Z")).union(.init(charactersIn: "0"..."9")))) ?? ""
    }
}

/// Any other search API, as typed in Settings.
struct CustomSearch {
    var url = UserDefaults.standard.string(forKey: "customSearchURL") ?? ""
    var header = UserDefaults.standard.string(forKey: "customSearchHeader") ?? ""
    var body = UserDefaults.standard.string(forKey: "customSearchBody") ?? ""
}

/// Finds the results in a search API's answer, whatever it calls them.
enum SearchResults {
    static func find(in json: Any) -> [SearchHit]? {
        var best: [SearchHit] = [], bestScore = -1, sawList = false
        func look(_ v: Any, path: String, depth: Int) {
            guard depth < 6 else { return }
            if let list = v as? [[String: Any]] {
                let hits = list.compactMap(hit)
                // Web results beat news, video or image lists of the same length.
                let score = hits.count * 2 + (["web", "organic"].contains { path.contains($0) } ? 5 : 0)
                if !hits.isEmpty, score > bestScore { (best, bestScore) = (hits, score) }
            } else if let o = v as? [String: Any] {
                for (k, x) in o {
                    let p = path + "/" + k.lowercased()
                    if x is [Any], ["results", "items", "hits", "organic", "organic_results", "data", "value"].contains(k.lowercased()) { sawList = true }
                    look(x, path: p, depth: depth + 1)
                }
            }
        }
        look(json, path: "", depth: 0)
        return bestScore >= 0 ? best : (sawList ? [] : nil)
    }

    private static func hit(_ o: [String: Any]) -> SearchHit? {
        func first(_ names: [String]) -> String? {
            for n in names {
                if let s = o[n] as? String, !s.trimmed.isEmpty { return s }
                if let a = o[n] as? [String], !a.isEmpty { return a.joined(separator: " … ") }
            }
            return nil
        }
        guard let url = first(["url", "link", "href"]), url.hasPrefix("http"), let title = first(["title", "name", "heading"]) else { return nil }
        let text = first(["content", "snippet", "description", "highlights", "snippets", "text", "summary", "extract"]) ?? ""
        let date = first(["publishedDate", "published_date", "page_age", "published", "date"]).flatMap(Freshness.parse)
        return SearchHit(title: plain(title), url: url, text: String(plain(text).prefix(500)), published: date)
    }

    /// Some APIs mark matches with HTML.
    private static func plain(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "<[^>]{1,40}>", with: "", options: .regularExpression)
        for (a, b) in [("&quot;", "\""), ("&#x27;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] { t = t.replacingOccurrences(of: a, with: b) }
        return t
    }
}

/// Search API keys, one JSON object in the Keychain (KeyVault).
enum SearchKeys {
    private static func all() -> [String: String] {
        KeyVault.shared.read(.search).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }
    static func get(_ p: SearchProvider) -> String { all()[p.rawValue] ?? "" }
    static func set(_ key: String, for p: SearchProvider) throws {
        var keys = all()
        guard (keys[p.rawValue] ?? "") != key.trimmed else { return }
        keys[p.rawValue] = key.trimmed.isEmpty ? nil : key.trimmed
        try KeyVault.shared.write(.search, keys.isEmpty ? nil : JSONEncoder().encode(keys))
    }
}

/// A SearXNG server: the copy Scripts/setup-searxng.sh installed, which Ahamingo starts when a lookup needs it and
/// stops when it quits, or one the user runs elsewhere (defaults `searxngURL`). It must allow json under search › formats.
enum SearXNG {
    static let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Context Lens/searxng")
    /// (AHAMINGO_SEARCH: a pretend server, for test runs only.)
    static let ownAddress = (TestRun.active ? ProcessInfo.processInfo.environment["AHAMINGO_SEARCH"] : nil) ?? "http://127.0.0.1:8917"
    static var isOurs: Bool { address == ownAddress }

    static var address: String {
        let s = (UserDefaults.standard.string(forKey: "searxngURL") ?? "").trimmed
        return s.isEmpty ? ownAddress : s.hasSuffix("/") ? String(s.dropLast()) : s
    }

    private static var python: URL { home.appendingPathComponent("venv/bin/python") }
    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: python.path) }

    static func isUp() async -> Bool {
        guard let u = URL(string: address + "/healthz") else { return false }
        return ((try? await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: 1)))?.1 as? HTTPURLResponse)?.statusCode == 200
    }

    @MainActor private static var server: Process?

    /// Starts our copy if it isn't running, and waits up to 6 seconds for it.
    static func ensureRunning() async {
        guard address == ownAddress, isInstalled else { return }
        if await isUp() { return }
        await MainActor.run {
            guard server?.isRunning != true else { return }
            let p = Process()
            p.executableURL = python
            p.arguments = ["-m", "searx.webapp"]
            p.currentDirectoryURL = home.appendingPathComponent("src")
            p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ANTHROPIC") }
                .merging(["SEARXNG_SETTINGS_PATH": home.appendingPathComponent("settings.yml").path]) { $1 }
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run(); server = p } catch { lensLog.notice("searxng: couldn't start: \(error.localizedDescription, privacy: .public)") }
        }
        for _ in 0..<30 {
            if await isUp() { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    @MainActor static func stop() {
        server?.terminate()
        server = nil
    }
}

enum Wikipedia {
    static func search(_ query: String) async throws -> [SearchHit] {
        guard !query.trimmed.isEmpty else { return [] }
        var c = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        c.queryItems = ["action": "query", "format": "json", "formatversion": "2", "generator": "search", "gsrsearch": query, "gsrlimit": "3",
                        "prop": "extracts|info", "exintro": "1", "explaintext": "1", "exlimit": "3", "inprop": "url"]
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        var r = URLRequest(url: c.url!, timeoutInterval: 8)
        r.setValue("ContextLens/1.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: r)
        let pages = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["query"] as? [String: Any])?["pages"] as? [[String: Any]] ?? []
        return pages.sorted { ($0["index"] as? Int ?? 9) < ($1["index"] as? Int ?? 9) }.compactMap { p in
            guard let t = p["title"] as? String, let u = p["fullurl"] as? String, let e = p["extract"] as? String, !e.isEmpty else { return nil }
            return SearchHit(title: t, url: u, text: String(e.prefix(1200)))
        }
    }
}

// MARK: - Settings

/// Settings › AI › Web search, for open source models.
struct SearchSection: View {
    @AppStorage("searchProvider") private var saved = ""
    @AppStorage("searxngURL") private var searxngURL = ""
    @AppStorage("searchBackup") private var backup = false
    @AppStorage("customSearchURL") private var url = ""
    @AppStorage("customSearchHeader") private var header = ""
    @AppStorage("customSearchBody") private var bodyJSON = ""
    @State private var key = ""
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?

    private var provider: SearchProvider { SearchProvider(rawValue: saved) ?? .current }

    var body: some View {
        Picker("Search with", selection: Binding(get: { provider }, set: { saved = $0.rawValue })) {
            ForEach(SearchProvider.allCases) { Text($0.label).tag($0) }
        }
        switch provider {
        case .wikipedia:
            note("Good for people, companies and places. It misses news and smaller things.")
        case .searxng:
            TextField("Address", text: $searxngURL, prompt: Text(SearXNG.ownAddress))
            note(SearXNG.isInstalled
                 ? "Installed on this Mac. Ahamingo starts it when a lookup needs it. Leave the address empty to use it."
                 : "To install it on this Mac, run Scripts/setup-searxng.sh in the Ahamingo source folder. Or enter the address of a server you already run.")
            Toggle("Use Tavily when web search is limited", isOn: $backup)
            note("Search engines sometimes limit a Mac that searches a lot. Lookups then use Wikipedia only, and the card says so. With this on, your search words go to Tavily, a search company, at those times.")
        case .tavily:
            keyField("API key (optional)")
            note("Works without a key for light use. A free key raises the limit.")
        case .brave, .exa:
            keyField("API key")
        case .custom:
            TextField("Address", text: $url, prompt: Text("https://api.example.com/search?q={query}"))
            TextField("Key header (optional)", text: $header, prompt: Text("X-API-Key, or Authorization"))
            keyField("API key")
            TextField("JSON to send (optional)", text: $bodyJSON, prompt: Text(#"{"query": "{query}"}"#))
            note("Copy these from the search API's documentation. {query} is replaced with the search words, and {key} with your key. If the header is Authorization, type the key as \"Bearer your-key\". Fill in the JSON only if the API needs a POST. Ahamingo finds the titles and links in the answer by itself.")
        }
        HStack {
            Button(testing ? "Testing…" : "Test") { test() }.disabled(testing)
            if let result {
                Text(result.text).font(.caption).foregroundStyle(result.ok ? Color.green : .orange).lineLimit(3)
            }
        }
        .onAppear { key = SearchKeys.get(provider) }
        .onChange(of: saved) { key = SearchKeys.get(provider); result = nil }
    }

    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary) }

    private func keyField(_ label: String) -> some View {
        HStack {
            SecureField(label, text: $key).onChange(of: key) { try? SearchKeys.set(key, for: provider) }
            if let page = provider.keyPage { Link("Get a key…", destination: page).font(.caption) }
        }
    }

    private func test() {
        let p = provider
        testing = true
        result = nil
        Task {
            let t0 = Date()
            do {
                let hits = try await p.search("Nobel Prize in Physics")
                result = hits.isEmpty ? (false, "It answered, but found nothing.")
                    : (true, String(format: "Works: %d results in %.1f s. First: %@", hits.count, Date().timeIntervalSince(t0), hits[0].title))
            } catch {
                let down = (error as? URLError)?.code == .cannotConnectToHost
                result = (false, (down ? "Nothing is running at that address." : error.localizedDescription) + (p == .wikipedia ? "" : " Until it works, lookups use Wikipedia."))
            }
            testing = false
        }
    }
}

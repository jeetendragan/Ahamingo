import Foundation

/// After a local model's first web search, it may take a few more steps by itself when the results fall short:
/// open one of the results' pages, or search again with other words. Only for questions (a card's explanation
/// keeps its one search, so it stays fast), and at most `allowed` steps.
///
/// Pages and snippets are written by strangers, so they never decide much: a page can only be one the search
/// returned, and a new search may only use words from the question, earlier searches and what the web returned,
/// never words that are only on the user's screen (else a page could have them sent off as a search).
enum SearchSteps {
    /// Set by the card for the request it makes (LensViewModel.run). 0: no extra steps.
    @TaskLocal static var allowed = 0

    enum Next: Equatable {
        case answer
        case search(String)
        case read(Int)
    }

    /// The model's one-line choice. Anything unclear means answer now.
    static func parse(_ reply: String, results: Int) -> Next {
        let line = reply.trimmed.components(separatedBy: "\n").first { !$0.trimmed.isEmpty }?.trimmed ?? ""
        let clean = line.trimmingCharacters(in: CharacterSet(charactersIn: "*`\"'. "))
        let upper = clean.uppercased()
        if upper.hasPrefix("READ") {
            let digits = clean.dropFirst(4).drop { !$0.isNumber }.prefix { $0.isNumber }
            if let n = Int(digits), (1...results).contains(n) { return .read(n) }
            return .answer
        }
        if upper.hasPrefix("SEARCH") {
            let words = clean.dropFirst(6).trimmingCharacters(in: CharacterSet(charactersIn: ":\"'` ").union(.whitespaces))
            return words.count >= 3 && words.count < 120 ? .search(words) : .answer
        }
        return .answer
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Words any search may add: they say what kind of fact is wanted, and give nothing away.
    private static let plain: Set<String> = ["date", "birth", "born", "birthday", "age"]

    /// A new search may only use words the user typed or the web already showed.
    static func allowedQuery(_ q: String, known: String) -> Bool {
        let have = Set(words(known)).union(plain)
        return !words(q).isEmpty && words(q).allSatisfy { have.contains($0) || $0.count <= 2 }
    }

    static let prompt = """


        Don't answer yet. First check: does the text of a result above actually state what the question asks for \
        (the exact hours, price, date, number or fact)? Being a page about the right thing is not enough.
        For how old someone is, that means their birth date: an age at some event, or in an article, isn't enough.
        - If a result is about the right thing but its text doesn't state it, reply: READ <its number>
        - If no result is about the right thing, reply: SEARCH <better search words>
        - Only if the answer is written in the results above, reply: ANSWER
        Reply with that one line only, like READ 1.
        """
}

/// Reads a web page as plain text, keeping the part that matters for a question.
enum PageReader {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 7
        c.httpCookieAcceptPolicy = .never
        return URLSession(configuration: c)
    }()

    /// Only ordinary web addresses: nothing on this Mac or the local network.
    static func isPublic(_ u: URL) -> Bool {
        guard let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = u.host?.lowercased(), host.contains("."), u.user == nil else { return false }
        if host.hasSuffix(".local") || host.hasSuffix(".localhost") || host.hasSuffix(".internal") { return false }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {   // an IP address: only public ones
            if [0, 10, 127].contains(parts[0]) || parts[0] == 169 && parts[1] == 254 || parts[0] == 192 && parts[1] == 168
                || parts[0] == 172 && (16...31).contains(parts[1]) || parts[0] == 100 && (64...127).contains(parts[1]) { return false }
        }
        return !host.contains(":")
    }

    static func fetch(_ u: URL) async -> String? {
        guard isPublic(u) else { return nil }
        var r = URLRequest(url: u)
        r.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                    forHTTPHeaderField: "User-Agent")
        r.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await session.data(for: r), let http = response as? HTTPURLResponse,
              http.statusCode == 200, data.count < 4_000_000,
              let final = http.url, isPublic(final) else { return nil }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "text/html").lowercased()
        guard type.contains("html") || type.contains("text/plain") else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Visible text, one block per line, with any schema.org facts (opening hours, address, price) first.
    static func text(html: String) -> String {
        var facts: [String] = []
        let ld = try! NSRegularExpression(pattern: #"<script[^>]*application/ld\+json[^>]*>(.*?)</script>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
        let ns = html as NSString
        for m in ld.matches(in: html, range: NSRange(location: 0, length: ns.length)).prefix(6) {
            let raw = ns.substring(with: m.range(at: 1))
            if let o = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) { facts += schemaFacts(o) }
            else {
                let j = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                if j.range(of: #"openingHours|address|telephone|price|startDate"#, options: .regularExpression) != nil { facts.append(String(j.prefix(1500))) }
            }
        }
        var t = html
        for tag in ["script", "style", "noscript", "svg", "head", "template", "iframe"] {
            t = t.replacingOccurrences(of: "(?s)<\(tag)\\b[^>]*>.*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        t = t.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"<(br|/p|/div|/li|/tr|/h\d|/td|/th|/dt|/dd|/section|/article|/header|/footer|/table|p|li|tr|h\d)\b[^>]*>"#,
                                   with: "\n", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        t = decode(t)
        let lines = t.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"[ \t\u{00A0}]+"#, with: " ", options: .regularExpression).trimmed }
            .filter { !$0.isEmpty }
        return (facts.map { "Facts: \($0)" } + lines).joined(separator: "\n")
    }

    /// A page's schema.org data as short lines: whose hours (the store's, its pharmacy's), day by day, and where it is.
    static func schemaFacts(_ o: Any, owner: String? = nil) -> [String] {
        if let list = o as? [Any] { return list.flatMap { schemaFacts($0, owner: owner) } }
        guard let d = o as? [String: Any] else { return [] }
        let name = [d["name"] as? String, (d["@type"] as? String).map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        let who = name.isEmpty ? owner ?? "Place" : name
        var out: [String] = []
        if let a = d["address"] as? [String: Any] {
            let parts = ["streetAddress", "addressLocality", "addressRegion", "postalCode"].compactMap { a[$0] as? String }
            if !parts.isEmpty { out.append("\(who) address: \(parts.joined(separator: ", "))") }
        }
        if let t = d["telephone"] as? String { out.append("\(who) phone: \(t)") }
        if let h = d["openingHours"] { out.append("\(who) opening hours: \((h as? [String])?.joined(separator: "; ") ?? "\(h)")") }
        for (k, v) in d where k.lowercased() == "openinghoursspecification" {
            let days = ((v as? [Any]) ?? [v]).compactMap { $0 as? [String: Any] }.map { s -> String in
                let day = (s["dayOfWeek"] as? String ?? (s["dayOfWeek"] as? [String])?.joined(separator: ", ") ?? "")
                    .replacingOccurrences(of: "http://schema.org/", with: "").replacingOccurrences(of: "https://schema.org/", with: "")
                let opens = s["opens"] as? String ?? "", closes = s["closes"] as? String ?? ""
                let range = opens == closes && opens.hasPrefix("00:00") ? "closed" : "\(opens)–\(closes)"
                let dates = [s["validFrom"] as? String, s["validThrough"] as? String].compactMap { $0 }
                return "\(day) \(range)\(dates.isEmpty ? "" : " (\(dates.joined(separator: " to ")))")"
            }
            if !days.isEmpty { out.append("\(who) hours: \(days.joined(separator: "; "))") }
        }
        if let offers = d["offers"] as? [String: Any], let price = offers["price"] { out.append("\(who) price: \(price) \(offers["priceCurrency"] as? String ?? "")") }
        if let start = d["startDate"] as? String { out.append("\(who) starts: \(start)") }
        for (k, v) in d where ["department", "@graph", "subOrganization", "containsPlace", "location"].contains(k) {
            out += schemaFacts(v, owner: who)
        }
        return out.map { String($0.prefix(900)) }
    }

    static func decode(_ s: String) -> String {
        var t = s
        for (a, b) in [("&nbsp;", " "), ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"),
                       ("&ndash;", "–"), ("&mdash;", "—"), ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&hellip;", "…")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        let re = try! NSRegularExpression(pattern: #"&#(x?)([0-9a-fA-F]{1,6});"#)
        let ns = t as NSString
        var out = t
        for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)).reversed() {
            let hex = ns.substring(with: m.range(at: 1)) == "x"
            guard let v = UInt32(ns.substring(with: m.range(at: 2)), radix: hex ? 16 : 10), let c = Unicode.Scalar(v) else { continue }
            out = (out as NSString).replacingCharacters(in: m.range, with: String(Character(c)))
        }
        return out
    }

    private static let common: Set<String> = ["the", "and", "for", "what", "when", "does", "did", "how", "who", "where", "which", "is", "are",
                                              "can", "you", "tell", "me", "please", "this", "that", "with", "from", "about", "time", "its", "it's"]
    private static let days = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
                               "mon", "tue", "wed", "thu", "fri", "sat", "sun", "am", "pm", "open", "opens", "close", "closes", "closed", "hours"]

    /// The lines that matter most for the question, in page order, with the line after each; at most `limit` characters.
    static func relevant(_ text: String, to question: String, limit: Int = 2500) -> String {
        let lines = text.components(separatedBy: "\n")
        guard text.count > limit else { return text }
        var keys = Set(SearchSteps.words(question).filter { $0.count >= 3 && !common.contains($0) })
        if !keys.isDisjoint(with: ["open", "opens", "close", "closes", "hours", "tomorrow", "today", "tonight", "weekend"]) { keys.formUnion(days) }
        // Holidays are written as dates on most pages.
        let holidays: [String: [String]] = ["christmas": ["december", "dec", "25", "holiday", "holidays"], "thanksgiving": ["november", "nov", "holiday"],
                                            "new": ["january", "jan", "holiday"], "eve": ["december", "dec", "24", "31"], "holiday": ["holidays", "closed"]]
        for (k, more) in holidays where keys.contains(k) { keys.formUnion(more) }
        let scored = lines.enumerated().map { i, l -> (Int, Int) in
            let w = Set(SearchSteps.words(l))
            return (i, w.intersection(keys).count * 3 + (l.hasPrefix("Facts:") ? 4 : 0) - (l.count > 400 ? 2 : 0))
        }
        var keep = Set<Int>(), size = 0
        for (i, score) in scored.sorted(by: { $0.1 > $1.1 }) where score > 0 {
            for j in [i, i + 1] where j < lines.count && !keep.contains(j) {
                let add = min(lines[j].count, lines[j].hasPrefix("Facts:") ? 900 : 500) + 1
                if size + add > limit { break }
                keep.insert(j); size += add
            }
            if size >= limit { break }
        }
        if keep.isEmpty { return String(text.prefix(limit)) }
        return keep.sorted().map { String(lines[$0].prefix(lines[$0].hasPrefix("Facts:") ? 900 : 500)) }.joined(separator: "\n")
    }

    /// Characters that can't be seen but can carry words.
    static func visible(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format || $0 == "\u{200D}" }))
    }
}

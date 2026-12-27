import Foundation

/// Inline source links in a card: words in the answer linked to the web page that backs them, like the links in
/// Google's AI answers. The model writes them (`[words](URL)`, or `[words](n)` with the number of a search result),
/// and every link is checked against the pages the search really returned: anything else becomes plain text.
/// When the model links nothing, words that name a source's site ("PBS SoCal" for pbssocal.org) or its page
/// ("Jensen Huang" for "Jensen Huang - Wikipedia"), and addresses written out in the text, are linked instead.
enum SourceLinks {
    /// At most this many links a card, so the answer stays readable.
    static let maxLinks = 5

    /// `[label](target)`, `[label][n]`, and the bare markers some models add after a claim (`[2]`, `【2】`).
    private static let link = try! NSRegularExpression(pattern: #"\[([^\[\]\n]+)\]\(\s*<?(\d{1,2}(?:\s*,\s*\d{1,2})+|[^()\s<>]+(?:\([^()\s]*\))?[^()\s<>]*)>?\s*\)|\[([^\[\]\n]+)\]\[(\d{1,2})\]"#)
    private static let nested = try! NSRegularExpression(pattern: #"^\[(\d{1,2})\](?:\((\S+)\))?$"#)
    private static let marker = try! NSRegularExpression(pattern: #"\s?(?:\[(\d{1,2}(?:\s*,\s*\d{1,2})*)\]|【(\d{1,2})[^】]*】)(?![\(\[])"#)

    /// The card's Markdown with links resolved against `pool` (the pages the search returned, in their numbered order).
    /// `streaming`: the text is still arriving, so an unfinished link at the end shows as its words, and nothing is added.
    static func resolve(_ markdown: String, pool: [Source], streaming: Bool = false, autoLink allowAuto: Bool = true) -> String {
        var budget = maxLinks
        var lines = markdown.components(separatedBy: "\n").enumerated().map { i, line -> String in
            let isTitle = line.trimmingCharacters(in: .whitespaces).hasPrefix("#") && i < 3
            return resolveLine(line, pool: pool, keepLinks: !isTitle, budget: &budget)
        }
        if streaming, let last = lines.last { lines[lines.count - 1] = hidePartial(last) }
        var out = lines.joined(separator: "\n")
        if allowAuto, !streaming, !pool.isEmpty, extract(from: out).isEmpty { out = autoLink(out, pool: pool) }
        return out
    }

    /// The text without any links, for the benchmark's grader and for plain copies.
    static func plain(_ markdown: String) -> String {
        let ns = markdown as NSString
        var out = markdown
        for m in link.matches(in: markdown, range: NSRange(location: 0, length: ns.length)).reversed() {
            let label = ns.substring(with: m.range(at: m.range(at: 1).location != NSNotFound ? 1 : 3))
            out = (out as NSString).replacingCharacters(in: m.range, with: label)
        }
        return out
    }

    /// The http(s) links in resolved text.
    static func extract(from text: String) -> [(label: String, url: URL)] {
        MarkdownLinks.extract(from: text)
    }

    // MARK: Resolving what the model wrote

    private static func resolveLine(_ line: String, pool: [Source], keepLinks: Bool, budget: inout Int) -> String {
        let ns = line as NSString
        var out = ""
        var at = 0
        var linked = Set<String>()
        for m in link.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            at = m.range.location + m.range.length
            let isRef = m.range(at: 1).location == NSNotFound
            let label = ns.substring(with: m.range(at: isRef ? 3 : 1))
            let target = ns.substring(with: m.range(at: isRef ? 4 : 2))
            if keepLinks, budget > 0, let url = match(target, in: pool), !linked.contains(url + label) {
                out += "[\(label)](\(url))"
                linked.insert(url + label)
                budget -= 1
            } else {
                out += label
            }
        }
        out += ns.substring(from: at)
        return pool.isEmpty ? out : stripMarkers(out, count: pool.count)
    }

    /// The pool page a link's target names: its number, its exact address, or the same page written slightly differently.
    static func match(_ target: String, in pool: [Source]) -> String? {
        var t = target.trimmingCharacters(in: CharacterSet(charactersIn: " #<>"))
        // Small models sometimes put the number and the address both: [words]([5](https://…)), or [words]([5]).
        if let m = nested.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) {
            let ns = t as NSString
            if m.range(at: 2).location != NSNotFound, let hit = match(ns.substring(with: m.range(at: 2)), in: pool) { return hit }
            t = ns.substring(with: m.range(at: 1))
        }
        // [words](7, 8): the first of them.
        if t.contains(","), let first = t.split(separator: ",").first, Int(first.trimmingCharacters(in: .whitespaces)) != nil {
            t = first.trimmingCharacters(in: .whitespaces)
        }
        if let n = Int(t) { return (1...pool.count).contains(n) ? pool[n - 1].url : nil }
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let key = pageKey(u)
        if let hit = pool.first(where: { URL(string: $0.url).map(pageKey) == key }) { return hit.url }
        // A deeper or shallower address on a site the search returned is most likely a slip: use the page the search found.
        let host = siteHost(u)
        let sameSite = pool.filter { URL(string: $0.url).map(siteHost) == host }
        func path(_ s: Source) -> String { URL(string: s.url)?.path ?? "" }
        let near = sameSite.first { u.path.count > 1 && (u.path.hasPrefix(path($0)) && path($0).count > 1 || path($0).hasPrefix(u.path)) }
        return (near ?? sameSite.first)?.url
    }

    /// Bare citation markers ("… in 2023 [2]") read as clutter once the words carry links.
    private static func stripMarkers(_ line: String, count: Int) -> String {
        let ns = line as NSString
        var out = line
        for m in marker.matches(in: line, range: NSRange(location: 0, length: ns.length)).reversed() {
            let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
            let numbers = ns.substring(with: r).split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard !numbers.isEmpty, numbers.allSatisfy({ (1...count).contains($0) }) else { continue }
            out = (out as NSString).replacingCharacters(in: m.range, with: "")
        }
        return out
    }

    /// While streaming, "[PBS So" or "[PBS SoCal](ht" at the end shows as "PBS So" / "PBS SoCal" until the link is complete.
    private static func hidePartial(_ line: String) -> String {
        guard let open = line.lastIndex(of: "[") else { return line }
        let tail = line[open...]
        if tail.range(of: #"^\[[^\]]*\]\([^)]*\)"#, options: .regularExpression) != nil { return line }
        if tail.range(of: #"^\[[^\]]*\]\[\d+\]"#, options: .regularExpression) != nil { return line }
        var label = String(tail.dropFirst())
        if let close = label.firstIndex(of: "]") { label = String(label[..<close]) }
        return String(line[..<open]) + label
    }

    private static func pageKey(_ u: URL) -> String {
        var path = u.path
        while path.hasSuffix("/") { path.removeLast() }
        return siteHost(u) + path.lowercased() + (u.query.map { "?" + $0 } ?? "")
    }

    private static func siteHost(_ u: URL) -> String {
        var h = (u.host ?? "").lowercased()
        for p in ["www.", "m.", "mobile."] where h.hasPrefix(p) { h.removeFirst(p.count) }
        return h
    }

    // MARK: Fallback when the model linked nothing

    /// Words in a line that can't take a link: the `**Label:**` of a fact row, code, and anything already linked.
    private static func protected(_ line: String) -> [NSRange] {
        let ns = line as NSString
        var ranges: [NSRange] = []
        let patterns = [#"^\s*(?:[-*•]\s+)?\*\*[^*]+\*\*:?"#, #"`[^`]*`"#, #"\[[^\]]*\]\([^)]*\)"#]
        for p in patterns {
            let re = try! NSRegularExpression(pattern: p)
            ranges += re.matches(in: line, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }
        return ranges
    }

    private static func autoLink(_ markdown: String, pool: [Source]) -> String {
        var lines = markdown.components(separatedBy: "\n")
        var used = Set<String>(), count = 0
        let sources = Array(pool.prefix(8))
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Not the heading or the type line under it.
            if trimmed.isEmpty || trimmed.hasPrefix("#") || (i < 3 && trimmed.hasPrefix("_")) { continue }
            var hits: [(NSRange, String)] = []
            let ns = line as NSString
            var blocked = protected(line)
            func free(_ r: NSRange) -> Bool { !blocked.contains { NSIntersectionRange($0, r).length > 0 } }
            func take(_ r: NSRange, _ url: String) {
                hits.append((r, url)); blocked.append(r); used.insert(url); count += 1
            }

            // An address written out ("pbs.org/pov/films/whilewewatched/") on a site the search returned.
            for m in urlLike.matches(in: line, range: NSRange(location: 0, length: ns.length)) where count < maxLinks && free(m.range) {
                var text = ns.substring(with: m.range)
                while let c = text.last, ".,;:)".contains(c) { text.removeLast() }
                let r = NSRange(location: m.range.location, length: (text as NSString).length)
                let full = text.lowercased().hasPrefix("http") ? text : "https://" + text
                guard let u = URL(string: full), u.host?.contains(".") == true else { continue }
                let host = siteHost(u)
                guard sources.contains(where: { URL(string: $0.url).map(siteHost) == host }) else { continue }
                let target = match(full, in: sources) ?? full
                take(r, target)
            }

            for s in sources where count < maxLinks && !used.contains(s.url) {
                for phrase in names(for: s) {
                    guard let r = find(phrase, in: line, where: free) else { continue }
                    take(r, s.url)
                    break
                }
            }
            guard !hits.isEmpty else { continue }
            var out = line
            for (r, url) in hits.sorted(by: { $0.0.location > $1.0.location }) {
                let label = (out as NSString).substring(with: r)
                out = (out as NSString).replacingCharacters(in: r, with: "[\(label)](\(url))")
            }
            lines[i] = out
            if count >= maxLinks { break }
        }
        return lines.joined(separator: "\n")
    }

    private static let urlLike = try! NSRegularExpression(
        pattern: #"(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s)\]]*)?"#, options: [.caseInsensitive])

    /// The ways a card may name a source: its site ("PBS.org", "PBS SoCal" for pbssocal.org, "VPM") or its page title
    /// before the site name ("Jensen Huang" in "Jensen Huang - Wikipedia").
    static func names(for s: Source) -> [Phrase] {
        var out: [Phrase] = []
        let separators = [" | ", " - ", " – ", " — ", " · ", ": "]
        var title = s.title
        for sep in separators { if let r = title.range(of: sep) { title = String(title[..<r.lowerBound]) } }
        title = title.trimmingCharacters(in: .whitespaces)
        let titleWords = title.split(separator: " ").count
        let host = URL(string: s.url).map(siteHost) ?? ""
        let parts = host.split(separator: ".").map(String.init)
        if parts.count >= 2 {
            // The registered name: "pbssocal" in pbssocal.org, "nytimes" in nytimes.com, "bbc" in bbc.co.uk.
            let tlds: Set<String> = ["co", "com", "org", "net", "ac", "gov", "edu"]
            var i = parts.count - 2
            if i > 0, tlds.contains(parts[i]), parts.last!.count == 2 { i -= 1 }
            let brand = parts[i]
            out.append(.site(brand: brand, domain: parts[i...].joined(separator: ".")))
        }
        // The site's own name first; the page's subject only when the site isn't named.
        if title.count <= 60, titleWords <= 6, title != s.url, title.first?.isUppercase == true,
           titleWords >= 2 || title.count >= 5 {
            out.append(.exact(title))
        }
        return out
    }

    enum Phrase {
        /// Words as written, matched whole and case-sensitively.
        case exact(String)
        /// One to three words that spell the site's name: "PBS SoCal" → pbssocal, "PBS.org" → pbs.org.
        case site(brand: String, domain: String)
    }

    private static let word = try! NSRegularExpression(pattern: #"[A-Za-z0-9][A-Za-z0-9.&'’-]*[A-Za-z0-9]|[A-Za-z0-9]"#)

    private static func find(_ phrase: Phrase, in line: String, where ok: (NSRange) -> Bool) -> NSRange? {
        let ns = line as NSString
        switch phrase {
        case .exact(let text):
            var search = NSRange(location: 0, length: ns.length)
            while true {
                let r = ns.range(of: text, options: [], range: search)
                guard r.location != NSNotFound else { return nil }
                let before = r.location > 0 ? ns.substring(with: NSRange(location: r.location - 1, length: 1)) : " "
                let afterAt = r.location + r.length
                let after = afterAt < ns.length ? ns.substring(with: NSRange(location: afterAt, length: 1)) : " "
                let boundary = before.rangeOfCharacter(from: .alphanumerics) == nil && after.rangeOfCharacter(from: .alphanumerics) == nil
                if boundary, ok(r) { return r }
                search = NSRange(location: afterAt, length: ns.length - afterAt)
            }
        case .site(let brand, let domain):
            guard brand.count >= 3 else { return nil }
            let words = word.matches(in: line, range: NSRange(location: 0, length: ns.length)).map(\.range)
            func squash(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." } }
            for i in words.indices {
                for n in 1...3 where i + n <= words.count {
                    let r = NSUnionRange(words[i], words[i + n - 1])
                    // Only names joined by spaces: "PBS SoCal", not "PBS, SoCal".
                    let raw = ns.substring(with: r)
                    if n > 1, raw.contains(where: { !$0.isLetter && !$0.isNumber && $0 != " " && $0 != "." }) { break }
                    let s = squash(raw)
                    let looksLikeName = raw.first?.isUppercase == true || raw.contains(".")
                    if looksLikeName, s == domain || (s.replacingOccurrences(of: ".", with: "") == brand && !s.contains(".")), ok(r) {
                        return r
                    }
                }
            }
            return nil
        }
    }
}

/// Maths the model wrote as LaTeX (`$O(n \log n)$`), as the card can show it: O(n log n). Prices ("$5 and $10") are left alone.
enum MathText {
    private static let inline = try! NSRegularExpression(pattern: #"\$\$([^$\n]{1,120})\$\$|\\\((.{1,120}?)\\\)|(?<![\w$\\])\$([^$\n]{1,80}?)\$(?![\w$])"#)

    static func tidy(_ s: String) -> String {
        guard s.contains("$") || s.contains("\\(") else { return s }
        let ns = s as NSString
        var out = s
        for m in inline.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let g = (1...3).first { m.range(at: $0).location != NSNotFound }!
            let inner = ns.substring(with: m.range(at: g))
            // `$5 and $` is money, not maths: maths starts with a letter or a backslash, or has an operator in it.
            if g == 3 {
                let first = inner.first!
                guard !first.isWhitespace, !(inner.last?.isWhitespace ?? true) else { continue }
                if first.isNumber, !inner.contains(where: { "^_\\=+".contains($0) }) { continue }
            }
            out = (out as NSString).replacingCharacters(in: m.range, with: plain(inner))
        }
        return out
    }

    private static let symbols: [(String, String)] = [
        ("\\times", "×"), ("\\cdot", "·"), ("\\leq", "≤"), ("\\le", "≤"), ("\\geq", "≥"), ("\\ge", "≥"), ("\\neq", "≠"), ("\\ne", "≠"),
        ("\\approx", "≈"), ("\\infty", "∞"), ("\\to", "→"), ("\\rightarrow", "→"), ("\\pm", "±"), ("\\sum", "∑"), ("\\pi", "π"),
        ("\\alpha", "α"), ("\\beta", "β"), ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"), ("\\sigma", "σ"), ("\\Theta", "Θ"),
        ("\\Omega", "Ω"), ("\\epsilon", "ε"), ("\\delta", "δ"), ("\\Delta", "Δ"), ("\\in", "∈"), ("\\ldots", "…"), ("\\dots", "…"),
        ("\\,", " "), ("\\;", " "), ("\\!", ""), ("\\ ", " "), ("\\{", "{"), ("\\}", "}"),
    ]
    private static let sup: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷",
                                                      "8": "⁸", "9": "⁹", "n": "ⁿ", "k": "ᵏ", "i": "ⁱ", "+": "⁺", "-": "⁻", "m": "ᵐ"]

    static func plain(_ math: String) -> String {
        var t = math
        t = t.replacingOccurrences(of: #"\\(?:text|mathrm|mathbf|mathit|operatorname)\{([^{}]*)\}"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, with: "$1/$2", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\\sqrt\{([^{}]*)\}"#, with: "√($1)", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\\(left|right|big|Big)\b"#, with: "", options: .regularExpression)
        for (a, b) in symbols.sorted(by: { $0.0.count > $1.0.count }) { t = t.replacingOccurrences(of: a, with: b) }
        // Powers as superscripts when every character has one (n², 2ⁿ), else n^(k+1).
        t = replace(#"\^\{([^{}]*)\}|\^(\w)"#, in: t) { g in
            let p = g[0] ?? g[1] ?? ""
            let up = p.compactMap { sup[$0] }
            return up.count == p.count ? String(up) : "^(\(p))"
        }
        t = t.replacingOccurrences(of: #"_\{([^{}]*)\}"#, with: "_$1", options: .regularExpression)
        // Named functions: \log n → log n.
        t = t.replacingOccurrences(of: #"\\([A-Za-z]+)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        return t.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static func replace(_ pattern: String, in s: String, _ f: ([String?]) -> String) -> String {
        let re = try! NSRegularExpression(pattern: pattern), ns = s as NSString
        var out = s
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let groups = (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
            out = (out as NSString).replacingCharacters(in: m.range, with: f(groups))
        }
        return out
    }
}

import Foundation

/// Takes out scores the model made up: small models fill in a `Ratings` line from habit ("Yelp 4.5") when no result gives one.
/// A score stays only when something the model read gives it for that site: a page of the site's own, or a text with
/// the site's name close by.
struct RatingCheck {
    /// Something the model read: a search result, a page, or what's on the screen (no address).
    struct Evidence {
        var url = ""
        var text: String
    }
    let evidence: [Evidence]

    private static let label = try! NSRegularExpression(pattern: #"^(\s*(?:[-*•]\s+)?\**(?:ratings?|reviews?|scores?)\b[^:\n]{0,24}:\**\s*)(.*)$"#, options: [.caseInsensitive])
    /// Link targets and source markers, whose digits aren't scores.
    private static let markup = try! NSRegularExpression(pattern: #"\]\([^)]*\)|\[\d{1,2}\]|\(\d{1,2}\)|【[^】]*】|[*_\[\]]"#)
    private static let number = try! NSRegularExpression(pattern: #"(?:(/\s?|out of )|(?<![\d.,]))(\d+(?:,\d{3})*(?:\.\d+)?)(?!\d)"#, options: [.caseInsensitive])
    /// What makes a whole number a score: "4/5", "4 stars", "4 out of 5".
    private static let scoreTail = try! NSRegularExpression(pattern: #"^\s?(?:/|stars?\b|★|⭐|out of\b)"#, options: [.caseInsensitive])

    /// The line without the scores nothing backs; nil when none are left. Lines that aren't about ratings come back as they are.
    func checked(_ line: String) -> String? {
        let ns = line as NSString
        guard let m = Self.label.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return line }
        let head = ns.substring(with: m.range(at: 1)), value = ns.substring(with: m.range(at: 2))
        let parts = Self.split(value)
        let kept = parts.filter(isBacked)
        if kept.count == parts.count { return line }
        // A site's name whose own score was never given says nothing by itself.
        return kept.contains { !Self.numbers(in: Self.plain($0)).isEmpty } ? head + kept.joined(separator: " · ") : nil
    }

    /// "Google 4.6 · Yelp 4.3 | IMDb 7.8; …"
    private static func split(_ s: String) -> [String] {
        s.replacingOccurrences(of: #"\s+[·•|]\s+|;\s+|,\s+(?=[\[*]*[A-Z])"#, with: "\u{1}", options: .regularExpression)
            .components(separatedBy: "\u{1}").map(\.trimmed).filter { !$0.isEmpty }
    }

    private static func plain(_ s: String) -> String {
        markup.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: " ")
    }

    private func isBacked(_ part: String) -> Bool {
        let plain = Self.plain(part)
        let said = Self.numbers(in: plain)
        guard let first = said.first else { return true }   // "Michelin Guide"
        let site = (plain as NSString).substring(to: first.range.location).lowercased()
            .components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        return said.allSatisfy { n in evidence.contains { Self.gives($0, n, site) } }
    }

    private struct Number { var value: Double, whole: Bool, scored: Bool, range: NSRange }

    /// The numbers in a text, without what they're out of ("4.5/5" is 4.5).
    private static func numbers(in s: String) -> [Number] {
        let ns = s as NSString
        return number.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.range(at: 1).location == NSNotFound else { return nil }
            let t = ns.substring(with: m.range(at: 2))
            guard let v = Double(t.replacingOccurrences(of: ",", with: "")) else { return nil }
            let end = m.range(at: 2).upperBound
            let tail = NSRange(location: 0, length: min(8, ns.length - end))
            let scored = scoreTail.firstMatch(in: ns.substring(with: NSRange(location: end, length: tail.length)), range: tail) != nil
            return Number(value: v, whole: !t.contains("."), scored: scored, range: m.range(at: 2))
        }
    }

    private static func gives(_ e: Evidence, _ n: Number, _ site: [String]) -> Bool {
        let host = URL(string: e.url)?.host?.lowercased() ?? ""
        let own = !site.isEmpty && host.contains(site.joined()) || site.count > 1 && host.contains(site[0]) && site[0].count > 3
        let ns = e.text as NSString
        for f in numbers(in: e.text) where abs(f.value - n.value) < 0.001 {
            // "4.0" isn't backed by any 4 on the page, only by "4 stars" or "4/5".
            if !n.whole, f.whole, !f.scored { continue }
            if own || site.isEmpty { return true }
            let from = max(0, f.range.location - 45), to = min(ns.length, f.range.upperBound + 45)
            let near = ns.substring(with: NSRange(location: from, length: to - from)).lowercased().filter(\.isLetter)
            if near.contains(site.joined()) || site.count > 1 && site[0].count > 3 && near.contains(site[0]) { return true }
        }
        return false
    }
}

/// Checks a streamed answer's ratings line before anyone sees it. Everything else goes through as it arrives.
struct RatingFilter {
    let check: RatingCheck
    private var held = ""
    private var passing = false

    init(_ check: RatingCheck) { self.check = check }

    private static let labels = ["rating", "review", "score"]

    /// Whether the start of a line is, or could become, a ratings line.
    private static func mayBeRatings(_ start: String) -> Bool {
        let s = start.lowercased().drop { " \t-*•".contains($0) }
        return s.isEmpty ? start.count < 8 : labels.contains { s.hasPrefix($0) || $0.hasPrefix(s) }
    }

    mutating func feed(_ text: String) -> String {
        var out = ""
        for ch in text {
            if ch == "\n" {
                if passing { out.append(ch) } else if let line = check.checked(held) { out += line + "\n" }
                held = ""; passing = false
            } else if passing {
                out.append(ch)
            } else {
                held.append(ch)
                if !Self.mayBeRatings(held) { out += held; held = ""; passing = true }
            }
        }
        return out
    }

    mutating func finish() -> String {
        defer { held = "" }
        return held.isEmpty ? "" : check.checked(held) ?? ""
    }
}

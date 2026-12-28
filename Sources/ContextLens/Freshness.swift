import Foundation

/// How old each web result is, worked out here: a small model takes "the latest rate" from last year's article when it's
/// the one that says it most plainly. Dated results get their age written next to them, and when some are recent and
/// others old or undated, the model is told which to believe about things that change.
enum Freshness {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let month = #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?"#
    /// Search engines put the date first: "Dec 10, 2026 · The Federal Reserve…".
    private static let lead = try! NSRegularExpression(pattern:
        #"^\W{0,3}(?:"# + month + #" (\d{1,2}),? (\d{4})|(\d{1,2}) "# + month + #",? (\d{4})|(\d{4})-(\d{2})-(\d{2})|(\d{1,3}) (hour|day|week|month)s? ago)\s*(?:[·—–|-]|\.{3}|…)"#,
        options: [.caseInsensitive])
    private static let inAddress = try! NSRegularExpression(pattern: #"/(20\d{2})[/-](\d{1,2})[/-](\d{1,2})(?:[/-]|$)"#)
    private static let calendar = Calendar(identifier: .gregorian)

    /// When a result was published, if the search said so: in its own field, at the start of its text, or in its address.
    static func date(of hit: SearchHit, now: Date = Date()) -> Date? {
        if let d = hit.published { return d <= now.addingTimeInterval(2 * 86400) ? d : nil }
        func make(_ y: Int?, _ m: Int?, _ d: Int?) -> Date? {
            guard let y, let m, let d, (1990...2100).contains(y), (1...12).contains(m), (1...31).contains(d),
                  let date = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)),
                  date <= now.addingTimeInterval(2 * 86400) else { return nil }
            return date
        }
        let ns = hit.text as NSString
        if let m = lead.firstMatch(in: hit.text, range: NSRange(location: 0, length: ns.length)) {
            func s(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            func n(_ i: Int) -> Int? { s(i).flatMap { Int($0) } }
            func name(_ i: Int) -> Int? { s(i).flatMap { months.firstIndex(of: String($0.lowercased().prefix(3))) }.map { $0 + 1 } }
            if let k = n(10), let unit = s(11)?.lowercased() {
                return now.addingTimeInterval(-Double(k) * ["hour": 3600, "day": 86400, "week": 7 * 86400, "month": 30.4 * 86400][unit]!)
            }
            return make(n(3), name(1), n(2)) ?? make(n(6), name(5), n(4)) ?? make(n(7), n(8), n(9))
        }
        let path = hit.url as NSString
        guard let m = inAddress.firstMatch(in: hit.url, range: NSRange(location: 0, length: path.length)) else { return nil }
        return make(Int(path.substring(with: m.range(at: 1))), Int(path.substring(with: m.range(at: 2))), Int(path.substring(with: m.range(at: 3))))
    }

    /// Dates as search APIs give them: "2026-12-10T14:03:00", "2026-12-10", "Wed, 10 Dec 2026 14:03:00 GMT".
    static func parse(_ s: String) -> Date? {
        if s.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil {
            let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
            return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for style in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd MMM yyyy"] {
            f.dateFormat = style
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    static func age(_ d: Date, now: Date) -> String {
        let days = Int((now.timeIntervalSince(d) / 86400).rounded())
        switch days {
        case ..<1: return "today"
        case 1: return "1 day ago"
        case ..<60: return "\(days) days ago"
        case ..<365: return "\(days / 30) months ago"
        case ..<730: return "over a year ago"
        default: return "over \(days / 365) years ago"
        }
    }

    /// Whether the results mix recent ones with old or undated ones.
    private static func mixed(_ dates: [Date?], _ hits: [SearchHit], now: Date) -> Bool {
        let days = dates.map { $0.map { now.timeIntervalSince($0) / 86400 } }
        guard days.contains(where: { $0.map { $0 < 120 } ?? false }) else { return false }
        return zip(days, hits).contains { d, h in d.map { $0 > 180 } ?? !isReference(h) }
    }

    /// Kept up to date, so a missing date means nothing.
    private static func isReference(_ h: SearchHit) -> Bool { h.url.contains("wikipedia.org/") }

    /// A line for under each result, and a rule for after them all. All empty when no result has a date.
    static func notes(for hits: [SearchHit], now: Date = Date()) -> (each: [String], rule: String) {
        let dates = hits.map { date(of: $0, now: now) }
        let mixed = mixed(dates, hits, now: now)
        let each = zip(dates, hits).map { d, h -> String in
            if let d { return "\n(Published \(age(d, now: now)).)" }
            return mixed && !isReference(h) ? "\n(No date given: it may be old.)" : ""
        }
        return (each, mixed ? "\n\nThese results are from different times. For anything that changes (a rate, a price, who holds a job, the latest version or news), go by the most recently published one that says it. Never give a figure from an old or undated result as the current one." : "")
    }
}

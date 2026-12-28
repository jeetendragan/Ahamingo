import Foundation

/// How old people are, worked out here instead of by the model: small models take an age from an old article, or count from
/// how old someone was at some event, and come out a year off. Web results that give a birth date get the age it makes today
/// written next to it.
enum Ages {
    struct Born: Equatable {
        var year: Int
        /// Missing when the text gives only the year.
        var month: Int?, day: Int?

        /// In our own words, so nothing a page wrote is repeated outside the marks around its text.
        var date: String {
            guard let month, let day else { return "\(year)" }
            return "\(day) \(["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][month - 1]) \(year)"
        }

        /// "95", or "94 or 95" when only the year is known.
        func age(on d: DateComponents) -> String? {
            guard let y = d.year, let m = d.month, let k = d.day else { return nil }
            let full = y - year
            guard (0...119).contains(full) else { return nil }
            guard let month, let day else { return full == 0 ? nil : "\(full - 1) or \(full)" }
            let had = (m, k) >= (month, day)
            guard had || full > 0 else { return nil }
            return "\(had ? full : full - 1)"
        }
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let month = #"(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?"#
    /// "born", "date of birth" or "birthday", a few words that aren't another sentence, then a date.
    private static let pattern = try! NSRegularExpression(pattern:
        #"\b(?:born|date of birth|birth ?date|birthday|d\.?o\.?b)\b(?:(?!\b(?:died|death|born)\b)[^.;\n0-9]){0,60}?"#
        + #"(?:(\d{1,2})(?:st|nd|rd|th)?(?: of)? ("# + month + #"),? (\d{4})|("# + month + #") (\d{1,2})(?:st|nd|rd|th)?,? (\d{4})|(\d{4})-(\d{2})-(\d{2})|(\d{4}))\b"#,
        options: [.caseInsensitive])
    /// What follows a birth date when the person has died: "– 5 May 2020", "- 2020", "; died …", "and died".
    private static let died = try! NSRegularExpression(pattern: #"^[^.\n]{0,40}?(?:\bdied\b|\bdeath\b|[–—-]\s*(?:\d{1,2} )?(?:"# + month + #" )?(?:\d{1,2}, )?\d{4}\b)"#,
                                                       options: [.caseInsensitive])

    /// Birth dates in a text, of people it doesn't say have died.
    static func births(in text: String) -> [Born] {
        let ns = text as NSString
        var out: [Born] = []
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            func part(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            func number(_ i: Int) -> Int? { part(i).flatMap { Int($0) } }
            func named(_ i: Int) -> Int? { part(i).flatMap { months.firstIndex(of: String($0.lowercased().prefix(3))) }.map { $0 + 1 } }
            let b: Born
            if let y = number(3) { b = Born(year: y, month: named(2), day: number(1)) }
            else if let y = number(6) { b = Born(year: y, month: named(4), day: number(5)) }
            else if let y = number(7) { b = Born(year: y, month: number(8), day: number(9)) }
            else if let y = number(10) { b = Born(year: y) } else { continue }
            if let mo = b.month, let d = b.day, !(1...12).contains(mo) || !(1...31).contains(d) { continue }
            let rest = ns.substring(from: m.range.upperBound)
            if died.firstMatch(in: rest, range: NSRange(location: 0, length: min(80, (rest as NSString).length))) != nil { continue }
            if !out.contains(b) { out.append(b) }
        }
        return out
    }

    /// A line for under a web result: what each birth date in it makes today. Empty when it has none.
    static func note(for text: String, on date: Date = Date()) -> String {
        let today = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        let lines = births(in: text).prefix(4).compactMap { b in b.age(on: today).map { "born \(b.date) makes \($0) years old today" } }
        return lines.isEmpty ? "" : "\n(Worked out from the birth date, if they're alive: \(lines.joined(separator: "; ")).)"
    }

    /// "is [36 years old", "(age 41)", "aged 41": an age said of now, not of then ("was 20 years old", "at age 20").
    private static let stated = try! NSRegularExpression(pattern:
        #"(?:\b(?:is|['’]s)(?: now| currently| about| around| approximately)? [\[*]{0,3}(\d{1,3})(?= ?-?years?[ -]old\b)|\((?:currently )?aged? (\d{1,3})\)|^\W{0,6}(?:current )?age:?\W{1,6}(\d{1,3})\b)"#,
        options: [.caseInsensitive])
    /// Lines about someone who has died are left alone.
    private static let gone = try! NSRegularExpression(pattern: #"\b(?:died|death|dead|deceased|passed away|late|killed|would (?:be|have))\b"#, options: [.caseInsensitive])

    /// An answer with its ages put right: where a line gives one full birth date and an age today that's a year or two off, the age
    /// is worked out again. Models get the date right far more often than the sum.
    static func corrected(_ markdown: String, on date: Date = Date()) -> String {
        guard markdown.range(of: #"\d{4}"#, options: .regularExpression) != nil else { return markdown }
        let today = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return markdown.components(separatedBy: "\n").map { line in
            let all = NSRange(location: 0, length: (line as NSString).length)
            let ages = stated.matches(in: line, range: all)
            guard ages.count == 1, gone.firstMatch(in: line, range: all) == nil else { return line }
            let born = births(in: line)
            guard born.count == 1, born[0].day != nil, let right = born[0].age(on: today),
                  let r = (1...3).map({ ages[0].range(at: $0) }).first(where: { $0.location != NSNotFound }),
                  // Further off, it's probably someone else's age ("her son is 40 years old").
                  let said = Int((line as NSString).substring(with: r)), let real = Int(right), abs(said - real) <= 2 else { return line }
            return (line as NSString).replacingCharacters(in: r, with: right)
        }.joined(separator: "\n")
    }

    /// The question is about someone's age.
    static func asked(_ question: String) -> Bool {
        question.range(of: #"\bhow old\b|\b(?:his|her|their|current|what) age\b|\bage of\b|['’]s age\b|\byears old\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Goes with the results of a question about an age.
    static let rule = "\n\nFor a living person's age, use the one worked out from a birth date above, and give the birth date. "
        + "An age in an article is how old they were when it was written, and an age at some event says nothing exact about today: never count from either. "
        + "If no result gives their birth date, say what the results do give and that the exact age isn't in them. "
        + "If they have died, say so, and how old they were. For anything that isn't a person, go by when it was founded, built or made."
}

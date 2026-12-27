import AppKit
import SwiftUI
import Vision

/// A person's picture from their Wikipedia page, shown beside the name on a card about a person.
struct PersonPhoto: Equatable {
    let name: String        // the card's title it belongs to
    let image: NSImage
    let page: URL           // the Wikipedia page it's from
}

/// Finds the right person's page, not just one with the same name. A wrong face is worse than none, so a page counts only if
/// its title is the card's name, Wikidata says it's a human being, and its opening mentions things the card says too.
enum PersonPhotos {
    /// Settings › Experience (defaults `personPhotos`). Off too when web search is off: the name goes to Wikipedia.
    static var enabled: Bool { UserDefaults.standard.object(forKey: "personPhotos") as? Bool ?? true }

    struct Page: Equatable {
        var title: String
        var url: URL
        var intro: String
        var item: String?       // Wikidata's id
        var thumbnail: URL?
    }

    /// Nothing about who was looked up stays on disk.
    private static let session = URLSession(configuration: .ephemeral)

    // MARK: Choosing

    /// The name to look for, when the card is about one person. Investors can be people or firms; Wikidata tells them apart.
    static func subject(of content: CardContent) -> String? {
        guard let title = content.title, let kind = content.kind, kind.isPerson || kind.isInvestor else { return nil }
        let name = SourceLinks.plain(title).replacingOccurrences(of: "*", with: "").trimmed
        guard (2...80).contains(name.count), !["people", "founders", "investors", "persons"].contains(kind.label.lowercased()) else { return nil }
        return name
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
    }

    private static func words(_ s: String) -> [String] {
        fold(s).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// "Dr. Fei-Fei Li (professor)" → fei, fei, li
    static func nameWords(_ s: String) -> [String] {
        let bare = s.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
        let honorifics: Set<String> = ["dr", "prof", "professor", "sir", "dame", "mr", "mrs", "ms", "lord", "lady"]
        let all = words(bare)
        let kept = all.filter { !honorifics.contains($0) }
        return kept.isEmpty ? all : kept
    }

    /// The same name, or one with a middle name or initial more ("George Bush", "George W. Bush").
    static func sameName(_ a: String, _ b: String) -> Bool {
        let x = nameWords(a), y = nameWords(b)
        if x == y { return !x.isEmpty }
        let (short, long) = x.count < y.count ? (x, y) : (y, x)
        guard short.count >= 2, short.first == long.first, short.last == long.last else { return false }
        return Set(short).isSubset(of: Set(long))
    }

    /// Words that fit thousands of people, so sharing them says nothing.
    private static let common: Set<String> = Set("""
        the and for his her she they their who has had was were are with from this that current recent known role person born since until also \
        president chief officer executive vice chairman chairwoman chair director founder cofounder ceo cfo cto coo head senior manager partner \
        university college school institute company inc llc corp group international national american british indian chinese canadian french german \
        australian america united states kingdom new york california london professor doctor engineer scientist researcher writer author actor actress \
        singer artist politician journalist investor entrepreneur businessman businesswoman business board member team award awards \
        january february march april may june july august september october november december prominence background context article page post \
        wikipedia education career notable early after before during in on at he it as an of to by
        """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))

    /// The names in a card (capitalised words: employers, places, works), without the person's own.
    static func marks(_ text: String, name: String) -> Set<String> {
        let own = Set(nameWords(name))
        var out = Set<String>()
        for w in SourceLinks.plain(text).components(separatedBy: CharacterSet.alphanumerics.inverted) where w.count >= 3 {
            guard let c = w.first, c.isUppercase || (w.count == 4 && Int(w) != nil) else { continue }
            let f = fold(w)
            // A year alone is in every biography.
            if Int(f) == nil, !common.contains(f), !own.contains(f) { out.insert(f) }
        }
        return out
    }

    /// The page about this person, or nil. `known`: pages the answer itself drew on, which need less proof.
    static func choose(_ pages: [Page], name: String, card: String, known: [String]) -> Page? {
        let marks = marks(card, name: name)
        // "CEO of Nvidia": what the card says they are, found in how the page introduces them, is as good as two other names.
        let identity = Self.marks(CardContent(card).identity ?? "", name: name)
        let knownTitles = Set(known.compactMap(wikiTitle).map(fold))
        var best: (page: Page, score: Int)?
        for p in pages where sameName(p.title, name) {
            let shared = marks.intersection(words(p.intro)).count + (identity.isDisjoint(with: words(String(p.intro.prefix(250)))) ? 0 : 1)
            let cited = knownTitles.contains(fold(p.title))
            guard shared >= (cited ? 1 : 2) else { continue }
            let score = shared + (cited ? 3 : 0) + (nameWords(p.title) == nameWords(name) ? 1 : 0)
            if score > best?.score ?? 0 { best = (p, score) }
        }
        return best?.page
    }

    /// "https://en.wikipedia.org/wiki/Ruth_Porat#Career" → "Ruth Porat"
    static func wikiTitle(_ url: String) -> String? {
        guard let u = URL(string: url), let host = u.host?.lowercased(), host == "wikipedia.org" || host.hasSuffix(".wikipedia.org"),
              u.path.hasPrefix("/wiki/") else { return nil }
        return String(u.path.dropFirst(6)).replacingOccurrences(of: "_", with: " ")
    }

    // MARK: Wikipedia

    static func get(_ host: String, _ query: [String: String]) async -> [String: Any]? {
        var c = URLComponents(string: "https://\(host)/w/api.php")!
        c.queryItems = query.merging(["format": "json", "formatversion": "2"]) { a, _ in a }
            .sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" alone, and servers read it as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let data = await load(c.url!) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func load(_ url: URL, limit: Int = 5_000_000) async -> Data? {
        var r = URLRequest(url: url, timeoutInterval: 8)
        r.setValue("Ahamingo/1.0 (macOS app)", forHTTPHeaderField: "User-Agent")
        let got: (Data, URLResponse)
        do { got = try await session.data(for: r) } catch {
            if !Task.isCancelled { lensLog.notice("wiki: \(url.host ?? "", privacy: .public) failed: \((error as? URLError)?.code.rawValue ?? -1, privacy: .public)") }
            return nil
        }
        let status = (got.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, got.0.count < limit else {
            lensLog.notice("wiki: \(url.host ?? "", privacy: .public) answered \(status, privacy: .public)")
            return nil
        }
        // An API that's busy or limiting answers 200 with an error inside.
        if url.path.hasSuffix("api.php"), let o = (try? JSONSerialization.jsonObject(with: got.0)) as? [String: Any],
           let e = o["error"] as? [String: Any] {
            lensLog.notice("wiki: \(url.host ?? "", privacy: .public) error \(e["code"] as? String ?? "?", privacy: .public)")
            return nil
        }
        return got.0
    }

    /// Wikipedia's pages for a name, best first.
    static func search(_ name: String) async -> [Page] {
        let o = await get("en.wikipedia.org", [
            "action": "query", "generator": "search", "gsrsearch": name, "gsrlimit": "6",
            "prop": "pageimages|pageprops|extracts|info", "piprop": "thumbnail|name", "pithumbsize": "330", "pilimit": "6",
            "ppprop": "wikibase_item|disambiguation", "exintro": "1", "explaintext": "1", "exlimit": "6", "inprop": "url"])
        return parse(o ?? [:])
    }

    /// The pages with these titles (from Wikipedia links the answer drew on), following redirects.
    static func pages(titled titles: [String]) async -> [Page] {
        guard !titles.isEmpty else { return [] }
        let o = await get("en.wikipedia.org", [
            "action": "query", "titles": titles.prefix(5).joined(separator: "|"), "redirects": "1",
            "prop": "pageimages|pageprops|extracts|info", "piprop": "thumbnail|name", "pithumbsize": "330", "pilimit": "5",
            "ppprop": "wikibase_item|disambiguation", "exintro": "1", "explaintext": "1", "exlimit": "5", "inprop": "url"])
        return parse(o ?? [:])
    }

    static func parse(_ o: [String: Any]) -> [Page] {
        let pages = (o["query"] as? [String: Any])?["pages"] as? [[String: Any]] ?? []
        return pages.sorted { ($0["index"] as? Int ?? 99) < ($1["index"] as? Int ?? 99) }.compactMap { p in
            let props = p["pageprops"] as? [String: Any] ?? [:]
            guard props["disambiguation"] == nil, let title = p["title"] as? String,
                  let url = (p["fullurl"] as? String).flatMap(URL.init(string:)) else { return nil }
            let thumb = ((p["thumbnail"] as? [String: Any])?["source"] as? String).flatMap(URL.init(string:))
            let file = p["pageimage"] as? String ?? ""
            return Page(title: title, url: url, intro: p["extract"] as? String ?? "", item: props["wikibase_item"] as? String,
                        thumbnail: isPortrait(file) ? thumb.flatMap { isWikimedia($0) ? $0 : nil } : nil)
        }
    }

    static func isWikimedia(_ u: URL) -> Bool { u.scheme == "https" && (u.host?.lowercased().hasSuffix(".wikimedia.org") ?? false) }

    /// Pages without a photo of the person sometimes lead with their signature, a logo or a map.
    static func isPortrait(_ file: String) -> Bool {
        let f = file.lowercased()
        return !f.isEmpty && !f.hasSuffix(".svg") && !["signature", "logo", "coat_of_arms", "autograph", "grave"].contains { f.contains($0) }
    }

    private static func claims(_ item: String, _ property: String) async -> [Any] {
        let o = await get("www.wikidata.org", ["action": "wbgetclaims", "entity": item, "property": property])
        let list = (o?["claims"] as? [String: Any])?[property] as? [[String: Any]] ?? []
        return list.compactMap { (($0["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"] }
    }

    private static func isHuman(_ item: String) async -> Bool {
        await claims(item, "P31").contains { ($0 as? [String: Any])?["id"] as? String == "Q5" }
    }

    /// The picture for a page that was chosen: its lead image, else the one Wikidata has.
    static func photo(for page: Page, name: String) async -> PersonPhoto? {
        guard let item = page.item, await isHuman(item) else { return nil }
        var from = page.thumbnail
        if from == nil, let file = await claims(item, "P18").first as? String, isPortrait(file.replacingOccurrences(of: " ", with: "_")) {
            var c = URLComponents(string: "https://commons.wikimedia.org")!
            c.path = "/wiki/Special:FilePath/" + file
            c.queryItems = [URLQueryItem(name: "width", value: "330")]
            from = c.url
        }
        guard let from, let data = await load(from), let image = await Task.detached(operation: { portrait(data) }).value else { return nil }
        return PersonPhoto(name: name, image: NSImage(cgImage: image, size: .zero), page: page.url)
    }

    // MARK: Cropping

    /// The picture cut to a square around the face.
    static func portrait(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 600] as CFDictionary) else { return nil }
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let face = request.results?.map(\.boundingBox).max { $0.width * $0.height < $1.width * $1.height }
        return image.cropping(to: square(in: CGSize(width: image.width, height: image.height), face: face))
    }

    /// `face` as Vision gives it: 0…1, from the bottom left. Without one, the top of a tall picture and the middle of a wide one.
    static func square(in size: CGSize, face: CGRect?) -> CGRect {
        let full = min(size.width, size.height)
        guard let face, face.width > 0 else { return CGRect(x: (size.width - full) / 2, y: 0, width: full, height: full).integral }
        let w = face.width * size.width, h = face.height * size.height
        let side = min(full, max(w, h) * 2.1)
        let cx = face.midX * size.width, cy = (1 - face.midY) * size.height - h * 0.08   // Vision's box leaves the hair out
        return CGRect(x: min(max(cx - side / 2, 0), size.width - side), y: min(max(cy - side / 2, 0), size.height - side),
                      width: side, height: side).integral
    }
}

/// One card's photo: the search starts as soon as the card has a name and a type, while the rest is still being written.
@MainActor
final class PhotoFinder {
    /// Photos from this run of the app, so a second card about someone has theirs at once. Only in memory.
    private static var seen: [URL: PersonPhoto] = [:]

    private var name: String?
    private var pages: [PersonPhotos.Page]?
    private var chosen = false
    private var settled: (card: String, known: [String])?
    /// Asked Wikipedia a second time, once the card was done.
    private var retried = false
    private var task: Task<Void, Never>?

    /// Called with the card's text as it grows, and once more when it's done. `show` gets the photo, if there is one.
    func update(_ markdown: String, known: [String], done: Bool, show: @escaping (PersonPhoto) -> Void) {
        // The name and type are there once a line follows them.
        guard done || markdown.trimmed.components(separatedBy: "\n").filter({ !$0.trimmed.isEmpty }).count > 2 else { return }
        guard let who = PersonPhotos.subject(of: CardContent(markdown)) else { return }
        if who != name {
            task?.cancel()
            name = who; pages = nil; chosen = false; settled = nil; retried = false
            task = Task { [weak self] in
                let found = await PersonPhotos.search(who)
                guard let self, !Task.isCancelled, self.name == who else { return }
                self.pages = found
                if let s = self.settled { self.pick(s.card, s.known, show) }
            }
        }
        // Checked against the whole card, so someone with the same name doesn't flash by on half of it.
        if done { settled = (markdown, known); pick(markdown, known, show) }
    }

    private func pick(_ card: String, _ known: [String], _ show: @escaping (PersonPhoto) -> Void) {
        guard let pages, let who = name, !chosen else { return }
        chosen = true
        guard let page = PersonPhotos.choose(pages, name: who, card: card, known: known) else {
            lensLog.notice("photo: no page is clearly this person (\(pages.count) found\(self.retried ? ", asked again" : ""))")
            guard !retried else { return }
            // The search ran on half a card, or failed: ask again with the whole card, and fetch the Wikipedia pages it drew on.
            retried = true
            task = Task { [weak self] in
                async let searched = PersonPhotos.search(who)
                async let cited = PersonPhotos.pages(titled: known.compactMap(PersonPhotos.wikiTitle))
                let (a, b) = await (searched, cited)
                guard let self, !Task.isCancelled, self.name == who else { return }
                self.pages = b + a.filter { p in !b.contains { $0.url == p.url } }
                self.chosen = false
                self.pick(card, known, show)
            }
            return
        }
        if let p = Self.seen[page.url] { return show(PersonPhoto(name: who, image: p.image, page: p.page)) }
        task = Task { [weak self] in
            let photo = await PersonPhotos.photo(for: page, name: who)
            guard let self, !Task.isCancelled, self.name == who else { return }
            lensLog.notice("photo: \(photo == nil ? "the page has none" : "shown", privacy: .public)")
            guard let photo else { return }
            if Self.seen.count > 60 { Self.seen.removeAll() }
            Self.seen[page.url] = photo
            show(photo)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        name = nil
    }
}

/// The photo beside the name. A click opens the page it's from.
struct PersonPhotoView: View {
    let photo: PersonPhoto
    let accent: Color
    @Environment(\.cardZoom) private var z
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button { openURL(photo.page) } label: {
            Image(nsImage: photo.image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: 62 * z, height: 62 * z)
                .clipShape(RoundedRectangle(cornerRadius: 13 * z, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13 * z, style: .continuous).strokeBorder(accent.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .help("Photo from Wikipedia. Click to open the page.")
        .accessibilityLabel("Photo of \(photo.name), from Wikipedia")
    }
}

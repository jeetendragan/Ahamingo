import AppKit
import AVFoundation
import MapKit
import SwiftUI

// MARK: - Places: a map, directions and pictures on a card about a place

/// What a card about a restaurant, bar, museum or other place shows under its facts: where it is, and what it looks like.
struct PlaceInfo: Equatable {
    let name: String                 // the card's title it belongs to
    var item: MKMapItem?
    var region: MKCoordinateRegion?
    var images: [PlaceImage] = []

    static func == (a: PlaceInfo, b: PlaceInfo) -> Bool {
        a.name == b.name && a.item === b.item && a.images.map(\.url) == b.images.map(\.url)
            && a.region?.center.latitude == b.region?.center.latitude && a.region?.span.latitudeDelta == b.region?.span.latitudeDelta
    }
}

struct PlaceImage: Equatable {
    let url: URL        // the picture
    let page: URL       // the page it's on
    let image: NSImage
}

enum Places {
    /// Settings › Experience (defaults `placeExtras`). Off too when web search is off: the name and address go to Apple Maps.
    static var enabled: Bool { UserDefaults.standard.object(forKey: "placeExtras") as? Bool ?? true }

    /// The place a card is about, with the words to find it on a map, or nil when the card isn't about one place.
    static func subject(of content: CardContent) -> (name: String, query: String, address: String?)? {
        guard let title = content.title, let kind = content.kind, kind.isPlace else { return nil }
        let name = SourceLinks.plain(title).replacingOccurrences(of: "*", with: "").trimmed
        guard (2...90).contains(name.count), !kind.label.lowercased().hasSuffix("s") || kind.label.lowercased().hasSuffix("ss") else { return nil }
        var address: String?, area: String?
        for line in content.body {
            let l = line.trimmed
            let item = l.hasPrefix("- ") || l.hasPrefix("* ") ? String(l.dropFirst(2)).trimmed : l
            guard let (label, value) = CardMarkdown.labelled(item) else { continue }
            let v = SourceLinks.plain(value).replacingOccurrences(of: "*", with: "").trimmed
            switch label.lowercased() {
            case "address", "where", "location", "located": if address == nil { address = v }
            case "neighbourhood", "neighborhood", "area": if area == nil { area = v }
            default: break
            }
        }
        // "35 West 8th Street, located in the West Village area" → its first part.
        if let a = address, let cut = a.range(of: #"[,;]?\s+(located|in the|near|between|just)\b"#, options: [.regularExpression, .caseInsensitive]),
           a[..<cut.lowerBound].rangeOfCharacter(from: .decimalDigits) != nil {
            address = String(a[..<cut.lowerBound])
        }
        let near = address ?? area ?? content.identity.map { i -> String in
            // "Spice-inspired bar in Greenwich Village" → "Greenwich Village"
            if let r = i.range(of: " in ", options: .backwards) { return String(i[r.upperBound...]) }
            return ""
        } ?? ""
        let query = near.isEmpty || near.lowercased().contains(name.lowercased()) ? (near.isEmpty ? name : near) : "\(name), \(near)"
        return (name, query, address)
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
    }
    private static func words(_ s: String) -> Set<String> {
        Set(fold(s).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 3 && !["the", "and", "bar", "cafe", "restaurant"].contains($0) })
    }

    /// Apple Maps' answer for it, only if its name is the card's (or, given an address, it's at that address).
    @MainActor static func locate(name: String, query: String, address: String?, isPOI: Bool) async -> (MKMapItem, MKCoordinateRegion)? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let response = try? await MKLocalSearch(request: request).start() {
            let own = words(name)
            for item in response.mapItems.prefix(5) {
                let theirs = words(item.name ?? "")
                let street = address.flatMap { $0.split(separator: " ").first.map(String.init) }
                let sameName = !own.isEmpty && (!own.isDisjoint(with: theirs) || fold(item.name ?? "") == fold(name))
                let sameStreet = street.map { s in Int(s) != nil && (item.placemark.subThoroughfare == s) } ?? false
                guard sameName || sameStreet else { continue }
                let poi = isPOI || item.pointOfInterestCategory != nil || item.placemark.thoroughfare != nil
                let region = poi ? MKCoordinateRegion(center: item.placemark.coordinate, latitudinalMeters: 900, longitudinalMeters: 900)
                                 : response.boundingRegion
                return (item, region)
            }
        }
        // The address alone still says where it is.
        guard let address, address.rangeOfCharacter(from: .decimalDigits) != nil,
              let mark = try? await CLGeocoder().geocodeAddressString(address).first, let loc = mark.location else { return nil }
        let item = MKMapItem(placemark: MKPlacemark(placemark: mark))
        item.name = name
        return (item, MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 900, longitudinalMeters: 900))
    }

    // MARK: Pictures

    /// Hosts whose page picture is the account's avatar or the site's own logo, not the place.
    private static let skipHosts = ["instagram.com", "facebook.com", "x.com", "twitter.com", "tiktok.com", "youtube.com", "linkedin.com",
                                    "threads.net", "reddit.com", "google.com", "apple.com"]

    static func looksLikeLogo(_ u: URL) -> Bool {
        let f = u.absoluteString.lowercased()
        return f.hasSuffix(".svg") || f.hasSuffix(".gif") || ["logo", "icon", "favicon", "sprite", "avatar", "placeholder", "default", "badge",
                                                              "map", "flag", "coat_of_arms", "seal", "signature", "banner-ad", "og-default"].contains { f.contains($0) }
    }

    /// The picture a page shows when it's shared (`og:image`), from its first 600 KB.
    static func pagePicture(_ page: URL) async -> URL? {
        guard let host = page.host?.lowercased(), !skipHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              let data = await PersonPhotos.load(page, limit: 3_000_000) else { return nil }
        let html = String(decoding: data.prefix(600_000), as: UTF8.self)
        return metaImage(in: html, base: page)
    }

    static func metaImage(in html: String, base: URL) -> URL? {
        for key in ["og:image:secure_url", "og:image", "twitter:image", "twitter:image:src"] {
            let k = NSRegularExpression.escapedPattern(for: key)
            let patterns = [#"<meta[^>]+(?:property|name)\s*=\s*["']"# + k + #"["'][^>]*content\s*=\s*["']([^"']+)["']"#,
                            #"<meta[^>]+content\s*=\s*["']([^"']+)["'][^>]*(?:property|name)\s*=\s*["']"# + k + #"["']"#]
            for p in patterns {
                guard let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive),
                      let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                      let r = Range(m.range(at: 1), in: html) else { continue }
                let raw = String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
                if let u = URL(string: raw, relativeTo: base)?.absoluteURL, u.scheme == "https", !looksLikeLogo(u) { return u }
            }
        }
        return nil
    }

    /// Photos on the place's Wikipedia page, when there's one clearly about it.
    static func wikipediaPictures(name: String, card: String, known: [String]) async -> [(URL, URL)] {
        let pages = await PersonPhotos.search(name)
        guard let page = PersonPhotos.choose(pages, name: name, card: card, known: known),
              let o = await PersonPhotos.get("en.wikipedia.org", [
                  "action": "query", "titles": page.title, "generator": "images", "gimlimit": "40",
                  "prop": "imageinfo", "iiprop": "url|size|mime", "iiurlwidth": "480"]) else { return [] }
        let list = (o["query"] as? [String: Any])?["pages"] as? [[String: Any]] ?? []
        return list.compactMap { p -> (URL, URL)? in
            guard let info = (p["imageinfo"] as? [[String: Any]])?.first, info["mime"] as? String == "image/jpeg",
                  (info["width"] as? Int ?? 0) >= 500, let s = info["thumburl"] as? String, let u = URL(string: s),
                  PersonPhotos.isWikimedia(u), !looksLikeLogo(u) else { return nil }
            return (u, page.url)
        }.prefix(6).map { $0 }
    }

    /// Small enough for the strip, and shaped like a photo (not a banner, an icon or a tall poster).
    static func thumbnail(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 420] as CFDictionary) else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w >= 180, h >= 110, (0.6...2.4).contains(w / h) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    static func pictures(name: String, card: String, pool: [Source]) async -> [PlaceImage] {
        async let wiki = wikipediaPictures(name: name, card: card, known: pool.map(\.url))
        let pages = pool.compactMap { URL(string: $0.url) }.prefix(6)
        var found: [(URL, URL)] = []
        await withTaskGroup(of: (Int, URL, URL)?.self) { g in
            for (i, p) in pages.enumerated() { g.addTask { await pagePicture(p).map { (i, $0, p) } } }
            for await r in g { if let r { found.append((r.1, r.2)); _ = r.0 } }
        }
        // The search's order: its first pages are the most about the place.
        found.sort { a, b in (pages.firstIndex(of: a.1) ?? 9) < (pages.firstIndex(of: b.1) ?? 9) }
        var all: [(URL, URL)] = []
        for c in found + (await wiki) where !all.contains(where: { $0.0 == c.0 }) { all.append(c) }
        var out: [PlaceImage] = []
        await withTaskGroup(of: (Int, PlaceImage)?.self) { g in
            for (i, c) in all.prefix(10).enumerated() {
                g.addTask {
                    guard let data = await PersonPhotos.load(c.0, limit: 8_000_000), let img = thumbnail(data) else { return nil }
                    return (i, PlaceImage(url: c.0, page: c.1, image: img))
                }
            }
            var got: [(Int, PlaceImage)] = []
            for await r in g { if let r { got.append(r) } }
            out = got.sorted { $0.0 < $1.0 }.map(\.1)
        }
        // The same picture under two addresses (a site and its CDN) shows once.
        var seen = Set<String>()
        return out.filter { seen.insert("\(Int($0.image.size.width))x\(Int($0.image.size.height))-\($0.url.lastPathComponent)").inserted }.prefix(8).map { $0 }
    }
}

/// One card's map and pictures, looked for once its answer is done.
@MainActor
final class PlaceFinder {
    private static var seen: [String: PlaceInfo] = [:]
    private var task: Task<Void, Never>?
    private var name: String?

    func update(_ markdown: String, pool: [Source], show: @escaping (PlaceInfo) -> Void) {
        let content = CardContent(markdown)
        guard let s = Places.subject(of: content), s.name != name else { return }
        task?.cancel()
        name = s.name
        if let p = Self.seen[s.name + "|" + s.query] { return show(p) }
        let isPOI = content.kind?.symbol == "fork.knife" || s.address != nil
        task = Task { [weak self] in
            var info = PlaceInfo(name: s.name)
            async let pictures = Places.pictures(name: s.name, card: markdown, pool: pool)
            if let (item, region) = await Places.locate(name: s.name, query: s.query, address: s.address, isPOI: isPOI) {
                info.item = item
                info.region = region
                guard let self, !Task.isCancelled, self.name == s.name else { return }
                show(info)
            }
            info.images = await pictures
            guard let self, !Task.isCancelled, self.name == s.name else { return }
            lensLog.notice("place: map \(info.item != nil, privacy: .public), \(info.images.count, privacy: .public) pictures")
            guard info.item != nil || !info.images.isEmpty else { return }
            if Self.seen.count > 40 { Self.seen.removeAll() }
            Self.seen[s.name + "|" + s.query] = info
            show(info)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        name = nil
    }
}

/// Pictures in a row that scrolls, then the map with directions.
struct PlaceView: View {
    let place: PlaceInfo
    let accent: Color
    /// The side column of an almost-full card: pictures in two rows and a taller map.
    var inRail = false
    @Environment(\.cardZoom) private var z
    @Environment(\.openURL) private var openURL

    private func picture(_ p: PlaceImage, width: CGFloat, height: CGFloat) -> some View {
        Button { openURL(p.page) } label: {
            Color.clear
                .frame(width: width, height: height)
                .overlay(Image(nsImage: p.image).resizable().interpolation(.high).aspectRatio(contentMode: .fill))
                .clipShape(RoundedRectangle(cornerRadius: 9 * z, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9 * z, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("From \(p.page.host ?? "the web"). Click to open the page.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if inRail, !place.images.isEmpty {
                RailTitle("Pictures")
                // Two rows that scroll sideways, so the map and sources stay in view.
                ScrollView(.horizontal) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(112), spacing: 8), count: place.images.count > 2 ? 2 : 1), spacing: 8) {
                        ForEach(place.images, id: \.url) { picture($0, width: 166, height: 112) }
                    }
                }
                .scrollIndicators(.never)
            } else if !place.images.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(place.images, id: \.url) { p in
                            picture(p, width: 138 * z, height: 96 * z)
                        }
                    }
                }
                .scrollIndicators(.never)
                .transition(.opacity)
            }
            if let item = place.item, let region = place.region {
                if inRail { RailTitle("Map").padding(.top, 8) }
                VStack(alignment: .leading, spacing: 0) {
                    PlaceMap(name: place.name, coordinate: item.placemark.coordinate, region: region, tint: accent)
                    .frame(height: inRail ? 260 : (z > 1.05 ? 180 : 150) * z)
                    HStack(spacing: 8) {
                        Text(address(item))
                            .font(.system(size: 11.5 * z))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
                        } label: {
                            Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                                .font(.system(size: 11.5 * z, weight: .semibold))
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Capsule().fill(accent.opacity(0.16)))
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                        .help("Directions in Maps (free). From there you can send them to your iPhone.")
                        Button { openURL(googleMaps(item)) } label: {
                            Image(systemName: "globe").font(.system(size: 11.5 * z, weight: .semibold))
                                .padding(5).background(Circle().fill(Color.primary.opacity(0.07)))
                        }
                        .buttonStyle(.plain)
                        .help("Open in Google Maps")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                }
                .background(Color.primary.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 10 * z, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10 * z, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                .transition(.opacity)
            }
        }
        .padding(.top, inRail ? 0 : 12)
    }

    private func address(_ item: MKMapItem) -> String {
        let p = item.placemark
        let street = [p.subThoroughfare, p.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let parts = [street.isEmpty ? nil : street, p.locality, p.administrativeArea].compactMap { $0 }
        return parts.isEmpty ? (p.title ?? place.name) : parts.joined(separator: ", ")
    }

    private func googleMaps(_ item: MKMapItem) -> URL {
        let c = item.placemark.coordinate
        var u = URLComponents(string: "https://www.google.com/maps/search/")!
        u.queryItems = [URLQueryItem(name: "api", value: "1"), URLQueryItem(name: "query", value: "\(place.name) \(c.latitude),\(c.longitude)")]
        return u.url!
    }
}

// MARK: - Saying a name

/// "MAH-gah ZOHL-tahn (Hungarian: Mága Zoltán)", from a card's Say it row: the name in its own language, spoken by a voice of that language.
struct Pronunciation: Equatable {
    var respelling: String
    var language: String?
    var native: String?

    static func isLabel(_ label: String) -> Bool {
        ["say it", "pronunciation", "pronounced", "how to say it"].contains(label.lowercased())
    }

    init(_ value: String) {
        var v = SourceLinks.plain(value).replacingOccurrences(of: "*", with: "").trimmed
        if let open = v.lastIndex(of: "("), v.hasSuffix(")") {
            let inner = v[v.index(after: open)..<v.index(before: v.endIndex)]
            let parts = inner.split(separator: ":", maxSplits: 1).map { $0.trimmed }
            language = parts.first.flatMap { $0.isEmpty ? nil : $0 }
            native = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
            v = String(v[..<open]).trimmed
        }
        respelling = v.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”/ "))
    }

    private static let aliases: [String: String] = [
        "mandarin": "zh-CN", "chinese": "zh-CN", "cantonese": "zh-HK", "taiwanese": "zh-TW", "farsi": "fa", "persian": "fa",
        "brazilian portuguese": "pt-BR", "portuguese": "pt-PT", "flemish": "nl-BE", "castilian": "es-ES", "spanish": "es",
        "latin american spanish": "es-MX", "mexican spanish": "es-MX", "punjabi": "pa", "tagalog": "fil", "filipino": "fil",
        "norwegian": "nb", "english": "en",
    ]

    /// The best installed voice for that language.
    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let name = language.lowercased().trimmed
        let all = AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
        let en = Locale(identifier: "en")
        let code = aliases[name] ?? all.map(\.language).first { lang in
            en.localizedString(forLanguageCode: lang)?.lowercased() == name || en.localizedString(forIdentifier: lang)?.lowercased() == name
        }
        guard let code else { return nil }
        let matching = all.filter { $0.language == code || $0.language.hasPrefix(code + "-") || code.hasPrefix($0.language) }
            .filter { $0.language.split(separator: "-").first == code.split(separator: "-").first }
        return matching.max { ($0.quality.rawValue, $0.language == code ? 1 : 0) < ($1.quality.rawValue, $1.language == code ? 1 : 0) }
    }
}

@MainActor final class NameVoice: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = NameVoice()
    private let synth = AVSpeechSynthesizer()

    /// The name as it's said in its language, when a voice for it is installed; else the English respelling.
    /// Returns what was used, for the button's help.
    @discardableResult
    func say(_ p: Pronunciation, name: String?, english: Bool = false) -> String {
        synth.stopSpeaking(at: .immediate)
        PersonaVoice.shared.stop()
        if !english, let lang = p.language, let v = Pronunciation.voice(for: lang), let words = p.native ?? name {
            let u = AVSpeechUtterance(string: words)
            u.voice = v
            u.rateMultiplier(0.85)
            synth.speak(u)
            return "\(v.name), \(lang)"
        }
        let u = AVSpeechUtterance(string: p.respelling.replacingOccurrences(of: "-", with: " ").lowercased())
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        u.rateMultiplier(0.85)
        synth.speak(u)
        return "English respelling"
    }
}

private extension AVSpeechUtterance {
    func rateMultiplier(_ m: Float) { rate = AVSpeechUtteranceDefaultSpeechRate * m }
}

/// The speaker button after a Say it row.
struct SayItButton: View {
    let pronunciation: Pronunciation
    let name: String?
    let accent: Color
    @Environment(\.cardZoom) private var z
    @State private var playing = false

    var body: some View {
        let native = pronunciation.language.flatMap(Pronunciation.voice(for:))
        Button {
            NameVoice.shared.say(pronunciation, name: name, english: NSEvent.modifierFlags.contains(.option))
            playing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { playing = false }
        } label: {
            Image(systemName: playing ? "speaker.wave.3.fill" : "speaker.wave.2.fill")
                .font(.system(size: 12 * z, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 26 * z, height: 26 * z)
                .background(Circle().fill(accent.opacity(0.14)))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(native.map { "Say it in \(pronunciation.language ?? "its language") (\($0.name)). ⌥-click: the English respelling." }
              ?? (pronunciation.language.map { "No \($0) voice is installed, so this reads the respelling. Add one in System Settings › Accessibility › Spoken Content › System voice › Manage Voices." }
                  ?? "Say it"))
        .accessibilityLabel("Say \(name ?? "the name")")
    }
}

// MARK: - Ratings

/// "Google 4.6 · Yelp 4.3 (1,200) · [Tripadvisor 4.5](url)" as small chips, each opening its page when it has one.
struct RatingChips: View {
    let value: String
    let accent: Color
    @Environment(\.cardZoom) private var z
    @Environment(\.openURL) private var openURL

    struct Chip: Equatable { var site: String; var score: String; var url: URL? }

    static func parse(_ value: String) -> [Chip] {
        var parts = value.components(separatedBy: " · ")
        if parts.count == 1 { parts = value.components(separatedBy: CharacterSet(charactersIn: ";|")) }
        if parts.count == 1 { parts = value.components(separatedBy: ", ").count > 1 && value.range(of: #"\d,\d{3}"#, options: .regularExpression) == nil
                                  ? value.components(separatedBy: ", ") : parts }
        let re = try! NSRegularExpression(pattern: #"^(.*?)[\s:]*((?:\d+(?:\.\d+)?)\s*(?:%|/\s*\d+(?:\.\d+)?|★|stars?)?(?:\s*\(.*\))?)\s*$"#)
        let chips = parts.compactMap { raw -> Chip? in
            let url = SourceLinks.extract(from: raw).first?.url
            let t = SourceLinks.plain(raw).replacingOccurrences(of: "*", with: "").trimmed
            guard !t.isEmpty else { return nil }
            let ns = t as NSString
            if let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)), m.range(at: 1).length > 0 {
                return Chip(site: ns.substring(with: m.range(at: 1)).trimmed, score: ns.substring(with: m.range(at: 2)).trimmed, url: url)
            }
            return Chip(site: t, score: "", url: url)
        }
        // "IMDb (varies)" next to real scores says nothing.
        return chips.contains { !$0.score.isEmpty } ? chips.filter { !$0.score.isEmpty } : chips
    }

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(Array(Self.parse(value).enumerated()), id: \.offset) { _, c in
                let label = HStack(spacing: 4) {
                    Text(c.site).foregroundStyle(.secondary)
                    if !c.score.isEmpty { Text(c.score).fontWeight(.semibold).foregroundStyle(.primary) }
                    if c.url != nil { Image(systemName: "arrow.up.right").font(.system(size: 8 * z, weight: .bold)).foregroundStyle(accent) }
                }
                .font(.system(size: 11.5 * z))
                .padding(.horizontal, 8).padding(.vertical, 3.5)
                .background(Capsule().fill(accent.opacity(0.10)))
                .overlay(Capsule().strokeBorder(accent.opacity(0.22), lineWidth: 0.5))
                if let u = c.url {
                    Button { openURL(u) } label: { label }.buttonStyle(.plain).help(u.host ?? u.absoluteString)
                } else {
                    label
                }
            }
        }
    }
}

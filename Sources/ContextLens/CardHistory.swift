import AppKit
import SwiftUI

// Previous chats: every card that got an answer is kept on this Mac, one JSON file per card in
// `~/Library/Application Support/Context Lens/cards/` (0600), the newest 1,000. Never uploaded. The
// one-shortcut menu's clock button and the menu bar's "Previous Chats…" open the list, as does every card's clock button; picking one
// reopens the card, where follow-ups carry on the conversation.

struct SavedCard: Codable, Identifiable, Equatable {
    struct SavedTurn: Codable, Equatable { var question: String?; var markdown: String }
    struct SavedSource: Codable, Equatable { var url: String; var title: String }

    var id: UUID
    var created: Date
    var updated: Date
    var app: String
    var window: String?
    var url: String?
    /// What it was about: the selection, the sentence under the pointer, or the page.
    var subject: String
    var turns: [SavedTurn]
    var sources: [SavedSource]
    /// "screen" or "general", for a first question.
    var scope: String?

    /// The card's own title (# Name), else the first question, else the subject.
    var title: String {
        if let first = turns.first {
            if first.question == nil, let h = first.markdown.split(separator: "\n").first(where: { $0.hasPrefix("# ") }) {
                return String(h.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if let q = first.question, !q.isEmpty {
                // The one-shortcut menu's own wording reads badly as a title: name what it was about instead.
                let about = String(subject.trimmed.prefix(60))
                if q.hasPrefix("Translate the selected text") { return "Translation: “\(about)”" }
                if q.hasPrefix("Summarize the selected text") { return "Summary: “\(about)”" }
                if q == AskStarters.summarize, let w = window, !w.isEmpty { return "Summary of \(w)" }
                return q
            }
        }
        return String(subject.prefix(80))
    }

    var kind: String? { turns.first.flatMap { LensViewModel.entityKind(in: $0.markdown) } }

    /// A line of the answer to show under the title.
    var gist: String {
        let md = turns.first?.markdown ?? ""
        let line = md.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("_") } ?? ""
        let plain = SourceLinks.plain(line).replacingOccurrences(of: "**", with: "")
        return plain.hasPrefix("- ") ? String(plain.dropFirst(2)) : plain
    }

    var host: String? { url.flatMap { URL(string: $0)?.host?.replacingOccurrences(of: "www.", with: "") } }

    func matches(_ q: String) -> Bool {
        let q = q.trimmed.lowercased()
        guard !q.isEmpty else { return true }
        let hay = ([title, subject, app, window ?? "", url ?? ""] + turns.flatMap { [$0.question ?? "", $0.markdown] })
            .joined(separator: "\n").lowercased()
        return q.split(separator: " ").allSatisfy { hay.contains($0) }
    }
}

@MainActor
final class CardHistory: ObservableObject {
    static let shared = CardHistory()
    static let limit = 1000
    /// Keep answered cards (defaults `saveCards`, on).
    static var enabled: Bool { UserDefaults.standard.object(forKey: "saveCards") as? Bool ?? true }

    @Published private(set) var cards: [SavedCard] = []   // newest first
    private var loaded = false
    let dir: URL = {
        let d = TestRun.folder.appendingPathComponent("cards", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return d
    }()

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted]; return e }()

    func load() {
        guard !loaded else { return }
        loaded = true
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        cards = files.filter { $0.pathExtension == "json" }
            .compactMap { try? Self.decoder.decode(SavedCard.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updated > $1.updated }
    }

    /// Saved lookups about what's in front now, most related first: same page or window, shared words, recent.
    func related(to c: SmartCues, now: Date = Date()) -> [(SavedCard, Double)] {
        guard Self.enabled else { return [] }
        load()
        let here = Set(SmartHistory.keywords([c.selection ?? "", c.word ?? "", c.sentence ?? ""].joined(separator: " ")))
        let titleWords = Set(SmartHistory.keywords(c.title ?? ""))
        return cards.prefix(300).compactMap { card -> (SavedCard, Double)? in
            var r = 0.0
            if let u = card.url, let v = c.url, u == v { r += 0.45 }
            else if let w = card.window, let t = c.title, !w.isEmpty, w == t { r += 0.4 }
            else if let h = card.host, h == c.host { r += 0.15 }
            else if card.app == c.app { r += 0.05 }
            let theirs = Set(SmartHistory.keywords([card.title, card.subject] .joined(separator: " ") + " " + card.turns.compactMap(\.question).joined(separator: " ")))
            if !theirs.isEmpty {
                let shared = Double(theirs.intersection(here).count) + 0.5 * Double(theirs.intersection(titleWords).count)
                r += min(0.45, shared * 0.12)
            }
            let hours = max(0, now.timeIntervalSince(card.updated) / 3600)
            r *= exp(-hours / 72)
            return r >= 0.3 ? (card, r) : nil
        }
        .sorted { $0.1 > $1.1 }
        .prefix(3).map { $0 }
    }

    /// For renders and tests: a list shown without reading or writing any files.
    func showOnly(_ list: [SavedCard]) { loaded = true; cards = list.sorted { $0.updated > $1.updated } }

    func save(_ card: SavedCard) {
        // An answer that was still being written, or a card still open, doesn't bring a deleted chat back.
        guard Self.enabled, !gone.contains(card.id) else { return }
        load()
        cards.removeAll { $0.id == card.id }
        cards.insert(card, at: 0)
        write(card)
        while cards.count > Self.limit, let old = cards.popLast() { remove(file: old.id) }
    }

    /// Deleted for good while the app has been open.
    private var gone: Set<UUID> = []

    /// For good: the file, its questions in the box's suggestions, the menu pick that opened it, and its part of the interaction log.
    func delete(_ id: UUID) {
        load()
        gone.insert(id)
        remove(file: id)
        let card = cards.first { $0.id == id }
        cards.removeAll { $0.id == id }
        if let card {
            TypingFeel.forget(card.turns.compactMap(\.question))
            SmartHistory.shared.forget(card)
        }
        InteractionLog.shared.forget(id, title: card?.title)
    }

    /// Every chat, for good, also files that can't be read any more. Returns their ids. What else is kept about them: ClearHistory.
    func deleteAll() -> [UUID] {
        load()
        let ids = cards.map(\.id)
        gone.formUnion(ids)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" { try? FileManager.default.removeItem(at: f) }
        cards = []
        return ids
    }

    private func file(_ id: UUID) -> URL { dir.appendingPathComponent(id.uuidString + ".json") }

    private func write(_ c: SavedCard) {
        guard let d = try? Self.encoder.encode(c) else { return }
        let url = file(c.id)
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func remove(file id: UUID) { try? FileManager.default.removeItem(at: file(id)) }
}

// MARK: - The list

@MainActor
final class HistoryModel: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { byKey = false; highlighted = 0 } } }
    @Published var highlighted = 0
    /// The highlight was moved with the arrow keys, not the pointer.
    var byKey = false
    /// The search box has the keyboard, so arrows, Return and Esc are the list's.
    @Published var searching = false
    /// Bumped to put the keyboard in the search box (⌘F).
    @Published var focusTick = 0
    /// For renders: a row held part of the way.
    var swipe: SwipeRow?
    let store = CardHistory.shared
    var open: ((SavedCard) -> Void)?

    var shown: [SavedCard] { Array(store.cards.filter { $0.matches(query) }.prefix(200)) }

    func move(_ d: Int) {
        let n = shown.count
        guard n > 0 else { return }
        byKey = true
        highlighted = highlighted < 0 ? (d > 0 ? 0 : n - 1) : (highlighted + d + n) % n
    }

    func pick(_ i: Int? = nil) {
        let list = shown
        let i = i ?? highlighted
        guard list.indices.contains(i) else { return }
        open?(list[i])
    }
}

struct HistoryView: View {
    @ObservedObject var vm: HistoryModel
    let onClose: () -> Void
    static let size = NSSize(width: 400, height: 470)
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let accent = PersonaStore.active.color
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
                Text("Previous chats").font(.system(size: 12.5, weight: .semibold))
                Text("on this Mac").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Close (Esc)")
            }
            .padding(.horizontal, 4)
            .background(WindowDragArea(onDrag: {}))
            ChatList(vm: vm, accent: accent)
        }
        .padding(8)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .background {
            GlassBackground()
            RadialGradient(colors: [accent.opacity(scheme == .dark ? 0.2 : 0.09), .clear], center: .topLeading, startRadius: 0, endRadius: 280)
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.14 : 0.5), lineWidth: 1)
            shape.strokeBorder(Color.black.opacity(scheme == .dark ? 0.5 : 0.10), lineWidth: 0.5)
        }
    }
}

/// The floating list. Opens by the pointer (or where the one-shortcut menu was); a pick reopens that card there.
@MainActor
final class HistoryController {
    private let lens: LensController
    private var panel: LensPanel?
    private var keyMonitor: Any?
    private var resign: NSObjectProtocol?
    private var model: HistoryModel?

    init(lens: LensController) { self.lens = lens }

    var isOpen: Bool { panel != nil }

    func toggle(near anchor: NSRect? = nil) {
        if panel != nil { return close() }
        CardHistory.shared.load()
        let mouse = NSEvent.mouseLocation
        let vm = HistoryModel()
        model = vm
        let size = HistoryView.size
        let p = makeCardPanel(size: size, glass: true)
        p.styleMask.remove(.resizable)
        p.minSize = NSSize(width: 100, height: 100)
        p.ownsKeys = true
        let host = NSHostingView(rootView: HistoryView(vm: vm, onClose: { [weak self] in self?.close() }))
        host.sizingOptions = []
        p.contentView = host
        let a = anchor ?? NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        let vf = (NSScreen.screens.first { $0.frame.intersects(a.insetBy(dx: -1, dy: -1)) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = a.minX, y = a.maxY - size.height
        if anchor == nil { x = mouse.x + 10; y = mouse.y - 14 - size.height }
        x = max(vf.minX, min(x, vf.maxX - size.width))
        y = max(vf.minY, min(y, vf.maxY - size.height))
        p.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        p.makeKeyAndOrderFront(nil)
        panel = p
        vm.open = { [weak self] saved in
            guard let self, let f = self.panel?.frame else { return }
            self.close()
            self.lens.reopen(saved, at: NSPoint(x: f.minX, y: f.maxY))
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.key(e) ?? false } ? nil : e
        }
        resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.panel === p { self?.close() } }
        }
        Metrics.shared.record("history_open", ["cards": CardHistory.shared.cards.count])
    }

    func close() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let resign { NotificationCenter.default.removeObserver(resign) }
        resign = nil
        panel?.orderOut(nil)
        panel = nil
        model = nil
    }

    private func key(_ e: NSEvent) -> Bool {
        guard let panel, e.window === panel, let vm = model else { return false }
        switch Int(e.keyCode) {
        case 53: close(); return true
        case 125: vm.move(1); return true
        case 126: vm.move(-1); return true
        case 36, 76: vm.pick(); return true
        default: return false
        }
    }
}

enum HistorySamples {
    static var all: [SavedCard] {
        let now = Date()
        func c(_ mins: Double, _ app: String, _ url: String?, _ subject: String, _ turns: [SavedCard.SavedTurn]) -> SavedCard {
            SavedCard(id: UUID(), created: now.addingTimeInterval(-mins * 60), updated: now.addingTimeInterval(-mins * 60), app: app, window: nil,
                      url: url, subject: subject, turns: turns, sources: [], scope: nil)
        }
        return [
            c(4, "Safari", "https://www.theverge.com/nvidia-rubin", "Rubin", [
                .init(question: nil, markdown: "# Nvidia Rubin\n_product · Nvidia's next AI platform_\nNvidia's GPU platform after Blackwell, paired with the Vera CPU.\n- **Ships:** second half of 2026"),
                .init(question: "How is it faster than Blackwell?", markdown: "More memory bandwidth (HBM4)…")]),
            c(38, "Google Chrome", "https://arxiv.org/abs/1706.03762", "Multi-head attention allows the model…", [
                .init(question: "Explain this simply, with an example", markdown: "Think of several readers each looking for something different in the same sentence…")]),
            c(95, "Slack", nil, "Kann jemand bitte den Bericht…", [
                .init(question: "Translate the selected text from German into English.", markdown: "“Can someone please finish the report by Friday? Thanks!”")]),
            c(60 * 26, "Safari", "https://en.wikipedia.org/wiki/Jensen_Huang", "Jensen Huang", [
                .init(question: nil, markdown: "# Jensen Huang\n_person · Nvidia co-founder and CEO_\nCo-founded Nvidia in 1993 and has led it since.")]),
        ]
    }
}

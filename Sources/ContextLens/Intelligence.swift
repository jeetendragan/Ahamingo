import SwiftUI

/// One switch for which models do what. Settings › AI. A profile only writes the settings each part already
/// reads (provider, model, editModel…), so any of them can still be changed by hand after ("Custom").
struct IntelligenceProfile: Identifiable, Equatable {
    let id: String
    let name: String
    let symbol: String
    let blurb: String
    /// Settings it writes. "{local}" is the open source model you use.
    let values: [String: Any]
    let needsClaude: Bool
    let needsLocal: Bool

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    static let privateOnly = IntelligenceProfile(
        id: "private", name: "On this Mac", symbol: "lock.fill",
        blurb: "A free model on your Mac does everything. What you look at never leaves it; only web searches do.",
        values: ["provider": "local", "editModel": "local:{local}",
                 "smartRanker": "local:{local}"],
        needsClaude: false, needsLocal: true)
    static let mixed = IntelligenceProfile(
        id: "mixed", name: "Mixed", symbol: "circle.lefthalf.filled",
        blurb: "Claude Haiku answers, quickly, and is paid per use. Edits stay on your Mac.",
        values: ["provider": "claude", "model": "claude-haiku-5-5", "editModel": "local:{local}", "smartRanker": "local:{local}"],
        needsClaude: true, needsLocal: true)
    static let best = IntelligenceProfile(
        id: "best", name: "Best answers", symbol: "star.fill",
        blurb: "Claude Sonnet for answers and edits. The most accurate, and it costs the most.",
        values: ["provider": "claude", "model": "claude-sonnet-5-5", "editModel": "claude:claude-sonnet-5-5", "smartRanker": "local:{local}"],
        needsClaude: true, needsLocal: false)
    static let all = [privateOnly, mixed, best]

    static var localModel: String {
        let m = AppSettings.shared.localModel
        return m.isEmpty ? Ollama.recommended.name : m
    }

    private func resolved(_ v: Any) -> Any {
        (v as? String)?.replacingOccurrences(of: "{local}", with: Self.localModel) ?? v
    }

    func apply() {
        let d = UserDefaults.standard
        if needsLocal, AppSettings.shared.localModel.isEmpty { d.set(Self.localModel, forKey: "localModel") }
        for (k, v) in values { d.set(resolved(v), forKey: k) }
        NotificationCenter.default.post(name: .intelligenceChanged, object: nil)
    }

    var isActive: Bool {
        let d = UserDefaults.standard
        let defaults: [String: String] = ["provider": "claude", "model": "claude-haiku-5-5", "editModel": "", "smartRanker": "local:gemma4:26b"]
        return values.allSatisfy { k, v in
            (d.string(forKey: k) ?? defaults[k] ?? "") == (resolved(v) as? String ?? "")
        }
    }

    static var current: IntelligenceProfile? { all.first { $0.isActive } }
}

extension Notification.Name {
    static let intelligenceChanged = Notification.Name("intelligenceChanged")
}

/// Where each job runs right now: on this Mac, or Claude (paid, sent to Anthropic). The live preview of
/// Settings › AI, read from the same settings the jobs read.
struct RoutingTable: View {
    struct Row: Identifiable {
        let id = UUID()
        let job: String
        let symbol: String
        let model: String
        let local: Bool
        var off = false
        var web = false
    }

    var refresh = 0

    static var rows: [Row] {
        let s = AppSettings.shared
        let local = s.provider == .local
        let cardModel = local ? (s.localModel.isEmpty ? "not set up" : s.localModel) : name(s.model)
        let quick = local ? (s.localModel.isEmpty ? "not set up" : s.localModel) : name(TermFinder.model)
        let edit: (String, Bool) = s.editModel.hasPrefix("local:") ? (String(s.editModel.dropFirst(6)), true)
            : s.editModel.hasPrefix("claude:") ? (name(String(s.editModel.dropFirst(7))), false) : (cardModel, local)
        let ranker = SmartSettings.ranker
        let rank: (String, Bool, Bool) = ranker == "off" ? ("instant guesses only", true, true)
            : ranker.hasPrefix("local:") ? (String(ranker.dropFirst(6)), true, false) : ("Claude Haiku", false, false)
        let search: (String, Bool) = !s.webSearch ? ("off", true)
            : local ? (SearchProvider.current.label.components(separatedBy: " (").first ?? "", true) : ("Claude's web search", false)
        return [
            Row(job: "Cards and questions", symbol: "rectangle.stack", model: cardModel, local: local),
            Row(job: "Web search", symbol: "globe", model: search.0, local: search.1, off: !s.webSearch, web: local),
            Row(job: "Suggestions and underlines", symbol: "text.badge.star", model: quick, local: local),
            Row(job: "Editing text", symbol: "pencil.line", model: edit.0, local: edit.1),
            Row(job: "The shortcut menu", symbol: "command", model: rank.0, local: rank.1, off: rank.2),
            Row(job: "Voice: listening and speaking", symbol: "waveform", model: "Apple speech", local: true),
        ]
    }

    /// Whether anything now goes to Claude (so a key is needed).
    static var usesClaude: Bool { rows.contains { !$0.local && !$0.off } }

    static func name(_ id: String) -> String {
        if id.contains("haiku") { return "Claude Haiku" }
        if id.contains("sonnet") { return "Claude Sonnet" }
        if id.contains("opus") { return "Claude Opus" }
        return id
    }

    var body: some View {
        let rows = Self.rows
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { r in
                HStack(spacing: 10) {
                    Image(systemName: r.symbol).frame(width: 18).foregroundStyle(.secondary)
                    Text(r.job)
                    Spacer()
                    Text(r.model).foregroundStyle(.secondary).lineLimit(1)
                    Badge(local: r.local, off: r.off, web: r.web)
                }
                .font(.callout)
                .padding(.vertical, 5)
                if r.id != rows.last?.id { Divider().opacity(0.5) }
            }
        }
        .id(refresh)
    }

    struct Badge: View {
        let local: Bool
        var off = false
        var web = false
        var body: some View {
            let (text, color): (String, Color) = off ? ("Off", .secondary) : web ? ("Web", .blue) : local ? ("On this Mac", .green) : ("Claude · paid", .orange)
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(color.opacity(0.13)))
                .frame(width: 92, alignment: .trailing)
        }
    }
}

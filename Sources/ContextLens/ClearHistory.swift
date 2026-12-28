import AppKit
import SwiftUI
import WebKit

/// "Clear All History…" in Settings › Privacy: everything Ahamingo remembers about what you looked up, at once and for good.
@MainActor
enum ClearHistory {
    /// Websites opened in previews: their cookies, sign-ins and stored files. The tests replace this.
    static var clearSites: () async -> Void = {
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// The log also holds what's left of chats deleted before deleting one cleaned up there too.
    static func run() async {
        let ids = CardHistory.shared.deleteAll()
        SmartHistory.shared.forget()
        UserDefaults.standard.removeObject(forKey: "askHistory")
        Metrics.shared.clear()
        let log = InteractionLog.shared
        await Task.detached { log.deleteAll(forgetting: ids) }.value
        await clearSites()
    }

    static func question(chats: Int, log: Bool) -> NSAlert {
        let a = NSAlert()
        a.icon = FlamingoArt.iconImage
        a.messageText = "Clear all history?"
        a.informativeText = "This deletes from this Mac, forever:\n"
            + ([chats == 0 ? nil : chats == 1 ? "your 1 chat" : "all \(chats.formatted()) chats", "past questions and menu picks", "usage stats",
                log ? "the interaction log, with its pictures of your screen" : nil,
                "cookies and sign-ins from page previews"] as [String?]).compactMap { $0 }.map { "• " + $0 }.joined(separator: "\n")
            + "\n\nYour settings and keys stay. Feedback you've sent and your own backups aren't touched."
        let clear = a.addButton(withTitle: "Clear All History")
        clear.hasDestructiveAction = true
        clear.keyEquivalent = ""   // never on Return
        a.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return a
    }

    static func ask(log: Bool, done: @escaping () -> Void) {
        CardHistory.shared.load()
        let a = question(chats: CardHistory.shared.cards.count, log: log)
        let answer: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .alertFirstButtonReturn else { return }
            Task { await run(); done() }
        }
        if let w = NSApp.keyWindow { a.beginSheetModal(for: w, completionHandler: answer) } else { answer(a.runModal()) }
    }
}

/// What Ahamingo keeps, how much of it there is, and the one button that clears it.
struct HistorySection: View {
    @AppStorage("saveCards") private var save = true
    @AppStorage("metricsEnabled") private var metrics = true
    @AppStorage("logInteractions") private var logging = false
    @ObservedObject private var store = CardHistory.shared
    /// Bytes in the interaction log. For renders: `sampleLog`.
    @State private var logged = 0
    @State private var cleared = false
    static var sampleLog: Int?

    var body: some View {
        Section {
            Toggle(isOn: $save) {
                Text("Keep previous chats")
                Text((store.cards.isEmpty ? "None yet." : store.cards.count == 1 ? "1 chat." : "\(store.cards.count.formatted()) chats.")
                     + " To delete just one, swipe left on it or right-click it.")
            }
            // The menu's memory of what you picked holds a few words of what you selected, so it follows this one.
            .onChange(of: save) { _, on in UserDefaults.standard.set(on, forKey: "smartHistory") }
            LabeledContent {
                Button("See Usage…") { openSettings(.health) }
                Toggle("Keep usage stats", isOn: $metrics).labelsHidden().toggleStyle(.switch)
            } label: {
                Text("Keep usage stats")
                Text("Counts and timings. No text.")
            }
            if logging || logged > 0 {
                LabeledContent {
                    Button("Manage…") { openSettings(.developer) }
                } label: {
                    Text("Interaction log")
                    Text("Text and pictures from your screen, for debugging. \(Int64(logged).formatted(.byteCount(style: .file))).")
                }
            }
            HStack {
                Text(cleared ? "All cleared." : "Nothing here is uploaded, unless you send feedback on an answer.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                // No destructive role: with it, the button stopped taking clicks once a question had been shown here.
                Button("Clear All History…") {
                    ClearHistory.ask(log: logging || logged > 0) { cleared = true; count() }
                }
            }
        } header: {
            Text("What it keeps, on this Mac")
        }
        .onAppear { store.load(); count() }
    }

    private func count() {
        if let s = Self.sampleLog { logged = s; return }
        let log = InteractionLog.shared
        Task { logged = await Task.detached { InteractionLog.days(in: log.directory).reduce(0) { $0 + InteractionLog.size(of: $1) } }.value }
    }
}

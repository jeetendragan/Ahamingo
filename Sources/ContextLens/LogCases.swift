import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Logged answers as benchmark cases, in the format of Benchmark/cases.json, with their screenshots beside them:
/// `ContextLens --eval <folder>/cases.json out.json <model>` asks any model the same things again. `must` and `wrong`
/// start empty: write down what a good answer says, and judge.py grades against it. What was answered at the time, its
/// rating and its timings are under `logged`. These are real screens: keep the folder out of the public Benchmark.
enum LogCases {
    /// Returns how many cases were written. Follow-ups are left out (a case is one question), and so are edits.
    @discardableResult
    static func export(from log: URL, to folder: URL, ratedOnly: Bool) throws -> Int {
        var answers: [(day: URL, line: [String: Any])] = []
        var ratings: [String: [String: Any]] = [:], closed: [String: [String: Any]] = [:]
        for day in InteractionLog.days(in: log) {
            guard let data = try? Data(contentsOf: day.appendingPathComponent("log.jsonl")) else { continue }
            for raw in data.split(separator: 0x0A) {
                guard let l = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { continue }
                switch l["type"] as? String {
                case "model" where ["explain", "ask"].contains(l["kind"] as? String) && l["outcome"] as? String == "ok": answers.append((day, l))
                case "rating": if let a = l["answer"] as? String { ratings[a] = l["rating"] as? String == "none" ? nil : l }   // the last one counts
                case "card_closed": if let s = l["session"] as? String { closed[s] = l }
                default: break
                }
            }
        }
        var cases: [[String: Any]] = []
        let fm = FileManager.default, shots = folder.appendingPathComponent("shots", isDirectory: true)
        let chosen = answers.filter { !ratedOnly || ratings[$0.line["id"] as? String ?? ""] != nil }
        guard !chosen.isEmpty else {
            throw LogError(message: ratedOnly ? "No rated answers yet. Press the thumbs up or down on a card first." : "No answers logged yet.")
        }
        try fm.createDirectory(at: shots, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (day, l) in chosen {
            let id = l["id"] as? String ?? UUID().uuidString
            let name = "log-" + day.lastPathComponent + "-" + id.prefix(8).lowercased()
            let c = l["context"] as? [String: Any] ?? [:]
            var out: [String: Any] = ["id": name, "tests": "From the log", "title": "", "facts": [String](), "not": [String](),
                                      "must": [String](), "wrong": [String](), "subject": "unsorted"]
            for k in ["word", "selection", "sentence", "page", "window", "url", "app"] { if let v = c[k] { out[k] = v } }
            for k in ["question", "scope"] { if let v = l[k] { out[k] = v } }
            if ["word", "selection", "sentence", "page"].allSatisfy({ c[$0] == nil }), l["question"] == nil { out["picture"] = true }
            let answer = l["response"] as? String ?? ""
            if let kind = LensViewModel.entityKind(in: answer) { out["subject"] = kind }
            var was: [String: Any] = ["answer": answer]
            for k in ["time", "model", "provider", "promptVersion", "build", "firstTextMs", "totalMs"] { if let v = l[k] { was[k] = v } }
            if let r = ratings[id] {
                was["rating"] = r["rating"]
                for k in ["reason", "note"] { if let v = r[k] { was[k] = v } }
            }
            if let s = l["session"] as? String, let end = closed[s] {
                for k in ["copies", "sourcesOpened", "followUps", "msAfterAnswer"] { if let v = end[k] { was[k] = v } }
            }
            out["logged"] = was
            if let file = c["screenshot"] as? String {
                let to = shots.appendingPathComponent(name + ".jpg")
                try? fm.removeItem(at: to)
                try? fm.copyItem(at: day.appendingPathComponent(file), to: to)
            }
            cases.append(out)
        }
        // Cases exported before keep the facts someone wrote for them.
        let file = folder.appendingPathComponent("cases.json")
        let old = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any])?["lookups"] as? [[String: Any]] ?? []
        let known = Set(old.compactMap { $0["id"] as? String })
        let all = old + cases.filter { !known.contains($0["id"] as? String ?? "") }
        try JSONSerialization.data(withJSONObject: ["lookups": all, "underlines": [Any]()],
                                   options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: file)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return cases.count
    }
}

// MARK: - Settings › Privacy & permissions

struct InteractionLogSection: View {
    @AppStorage("logInteractions") private var on = false
    @AppStorage("logLimitMB") private var limit = 1000
    @State private var summary = InteractionLog.Summary()
    @State private var confirm = false
    @State private var message = ""
    @State private var failed = false
    private let log = InteractionLog.shared

    var body: some View {
        Section("Interaction log") {
            Toggle("Log everything I do with Ahamingo, for debugging and improving it", isOn: $on)
            Text("Keeps what you selected, the screenshot, the app and window, the settings and model, the full prompt and answer, timings, errors, and what you did next. Adds thumbs up and down to cards. It's only on this Mac, but it holds whatever was on your screen, unencrypted.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Keep up to", selection: $limit) {
                ForEach(InteractionLog.limits, id: \.self) { Text($0 < 1000 ? "\($0) MB" : "\($0 / 1000) GB").tag($0) }
            }
            HStack {
                Text(summary.lines == 0 ? "Nothing logged yet"
                     : "\(summary.lines.formatted()) entries, \(Int64(summary.bytes).formatted(.byteCount(style: .file)))\(summary.first.map { ", since \($0)" } ?? "")")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                Menu("Export…") {
                    Button("Today") { export(1) }
                    Button("Last 7 days") { export(7) }
                    Button("Everything") { export(nil) }
                }
                .fixedSize()
                Button("Make Benchmark Cases…") { makeCases() }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([log.directory]) }
                Spacer()
                Button("Delete All…") { confirm = true }
            }
            .controlSize(.small)
            .disabled(summary.lines == 0)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(failed ? .orange : .green) }
        }
        .confirmationDialog("Delete the whole interaction log? This can't be undone.", isPresented: $confirm) {
            Button("Delete All", role: .destructive) { log.deleteAll(); message = ""; refresh() }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        let log = log
        Task { summary = await Task.detached { log.summary() }.value }
    }

    private func say(_ text: String, failed f: Bool = false) { message = text; failed = f }

    private func export(_ days: Int?) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.zip]
        p.nameFieldStringValue = "accha-log-\(InteractionLog.day(Date())).zip"
        p.message = "The file holds text and pictures from your screen. Look through it before you share it."
        guard p.runModal() == .OK, let url = p.url else { return }
        say("Exporting…")
        let log = log
        Task {
            do {
                try await Task.detached { try log.export(days: days, to: url) }.value
                say("Saved \(url.lastPathComponent).")
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { say(error.localizedDescription, failed: true) }
        }
    }

    private func makeCases() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = "Put Cases Here"
        p.message = "Writes the answers you rated as benchmark cases, with their screenshots. They're from your real screen, so pick a private folder."
        guard p.runModal() == .OK, let url = p.url else { return }
        log.flush()
        do {
            let n = try LogCases.export(from: log.directory, to: url, ratedOnly: true)
            say("\(n) rated answer\(n == 1 ? "" : "s") in \(url.lastPathComponent)/cases.json.")
            NSWorkspace.shared.activateFileViewerSelecting([url.appendingPathComponent("cases.json")])
        } catch { say(error.localizedDescription, failed: true) }
    }
}

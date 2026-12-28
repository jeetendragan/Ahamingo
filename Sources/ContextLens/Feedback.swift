import SwiftUI

// Feedback on an answer, sent to the people who make Ahamingo. A thumb opens a sheet that shows, and lets you edit,
// everything that would be sent; nothing leaves the Mac until Send is pressed, and Cancel takes the thumb back.
// The other end is feedback-server/, which can only take feedback in. Nothing about the person, the Mac, the app or the
// page they were in is added, and never a screenshot. The address is public, like all of this code, so there's no secret here.

enum Rating: String, Codable {
    case up, down
    static let reasons = ["Wrong facts", "Wrong thing", "Missed the point", "Too long", "Too slow"]
}

/// What the sheet shows, and exactly what is sent: `body` is made from these fields and nothing else.
struct FeedbackDraft: Equatable {
    struct Link: Codable, Equatable { var url: String, title: String }

    var rating: Rating
    var reason: String?
    var note = ""
    var selected = ""
    var question = ""
    var answer = ""
    var sources: [Link] = []
    let model: String
    let version: String

    /// The longest the server takes, in UTF-16 units (feedback-server/worker.js has the same numbers).
    static let maxNote = 2_000, maxSelected = 2_000, maxQuestion = 4_000, maxAnswer = 20_000, maxSources = 20

    init(rating: Rating, selected: String = "", question: String? = nil, answer: String, sources: [Link] = [], model: String,
         version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "test") {
        self.rating = rating
        self.selected = Self.cut(selected, Self.maxSelected)
        self.question = Self.cut(question ?? "", Self.maxQuestion)
        self.answer = Self.cut(answer, Self.maxAnswer)
        self.sources = Array(sources.filter { $0.url.utf16.count <= 1_000 && $0.url.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil }
            .map { Link(url: $0.url, title: Self.cut($0.title, 300)) }.prefix(Self.maxSources))
        self.model = String(model.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_.:/@+-".unicodeScalars.contains($0)) }.map(Character.init).prefix(100))
        self.version = version
    }

    static func limit(_ k: WritableKeyPath<FeedbackDraft, String>) -> Int {
        k == \.note ? maxNote : k == \.selected ? maxSelected : k == \.question ? maxQuestion : maxAnswer
    }

    /// Cut to `max` UTF-16 units without splitting a character.
    static func cut(_ s: String, _ max: Int) -> String {
        guard s.utf16.count > max else { return s }
        var out = "", n = 0
        for c in s {
            n += c.utf16.count
            if n > max { break }
            out.append(c)
        }
        return out
    }

    /// An answer as it reads on the card, without the Markdown: the links are in the sources.
    static func readable(_ markdown: String) -> String {
        SourceLinks.plain(markdown).components(separatedBy: "\n").map { line in
            var l = line.replacingOccurrences(of: #"^\s*#{1,6}\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
            if let r = l.range(of: #"^\s*_.*_\s*$"#, options: .regularExpression) { l = l[r].trimmingCharacters(in: CharacterSet(charactersIn: "_ ")) }
            return l.replacingOccurrences(of: #"^(\s*)[-*]\s+"#, with: "$1• ", options: .regularExpression)
        }.joined(separator: "\n")
    }

    /// The line under the text: the rest of what goes along.
    var alsoSent: String {
        ["Thumbs \(rating.rawValue)", reason, model, "Ahamingo \(version)"].compactMap { $0 }.joined(separator: " · ")
    }

    func body() throws -> Data {
        struct Body: Encodable {
            let rating: Rating, reason, note, selected, question, answer: String?, sources: [Link], model, version: String
        }
        func text(_ s: String, _ max: Int) -> String? { s.trimmed.isEmpty ? nil : Self.cut(s, max) }
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return try e.encode(Body(rating: rating, reason: reason, note: text(note, Self.maxNote), selected: text(selected, Self.maxSelected),
                                 question: text(question, Self.maxQuestion), answer: text(answer, Self.maxAnswer), sources: sources, model: model, version: version))
    }
}

enum FeedbackState: Equatable { case editing, sending, failed(String) }

struct FeedbackError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

enum FeedbackBox {
    static let address = URL(string: "https://feedback.ahamingo.workers.dev/v1/feedback")!

    /// Defaults `feedbackURL` can point at a server on this Mac, for testing, and nowhere else.
    /// Test runs never reach the real one unless they name it.
    static func destination(override: String? = UserDefaults.standard.string(forKey: "feedbackURL"), test: Bool = TestRun.active) -> URL? {
        if let override, let url = URL(string: override) {
            if url == address { return url }
            if url.scheme == "http", ["127.0.0.1", "localhost"].contains(url.host ?? "") { return url }
        }
        return test ? nil : address
    }

    static func send(_ draft: FeedbackDraft, to url: URL? = destination()) async throws {
        guard let url else { throw FeedbackError(message: "This is a test run, so nothing was sent.") }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.httpBody = try draft.body()
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The usual ones say which macOS and which languages this Mac has.
        r.setValue("Ahamingo", forHTTPHeaderField: "User-Agent")
        r.setValue("en", forHTTPHeaderField: "Accept-Language")
        // No cookies, cache or saved sign-ins.
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCache = nil
        let session = URLSession(configuration: c, delegate: StayPut(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let status: Int
        do {
            status = ((try await session.data(for: r)).1 as? HTTPURLResponse)?.statusCode ?? 0
        } catch let e as URLError {
            switch e.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                throw FeedbackError(message: "You're offline, so this wasn't sent. Try again once you're connected.")
            // It may have arrived. The server keeps one copy of the same feedback.
            case .timedOut, .networkConnectionLost:
                throw FeedbackError(message: "No reply came back. Try again: it won't be saved twice.")
            default:
                throw FeedbackError(message: "Couldn't reach Ahamingo's feedback server, so this wasn't sent. Try again later.")
            }
        }
        switch status {
        case 201: return
        case 429: throw FeedbackError(message: "That's a lot at once, so this wasn't sent. Try again in a minute.")
        case 400, 413, 415: throw FeedbackError(message: "The server didn't accept this. A newer version of Ahamingo may fix it.")
        default: throw FeedbackError(message: "The feedback server can't take this right now. Try again later.")
        }
    }

    /// Feedback goes to that one address or nowhere.
    private final class StayPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

// MARK: - The sheet

/// In the card's colour even while another app is in front, when AppKit's own prominent button turns grey.
private struct SendButton: ButtonStyle {
    let accent: Color
    @Environment(\.isEnabled) private var on
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 14).frame(minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(accent.opacity(configuration.isPressed || !on ? 0.7 : 1)))
            .contentShape(Rectangle())
    }
}

/// Over the card, from the thumb until Send or Cancel.
struct FeedbackSheet: View {
    @ObservedObject var vm: LensViewModel
    let accent: Color
    let zoom: CGFloat
    @FocusState private var noteFocused: Bool
    @Environment(\.colorScheme) private var scheme

    static let promise = "Goes only to the people who make Ahamingo. Remove anything private first. Deleted within 30 days."

    private var sending: Bool { vm.feedbackState == .sending }

    var body: some View {
        if let draft = vm.outgoing {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if draft.rating == .down { reasons(draft) }
                        box { field(draft.rating == .up ? "What was good? (optional)" : "What should it have said? (optional)", \.note).focused($noteFocused) }
                        Text("This is what's sent. Edit or remove any of it.")
                            .font(.system(size: 11.5 * zoom)).foregroundStyle(.secondary)
                        part("What you looked at", \.selected)
                        part("Your question", \.question)
                        part("The answer", \.answer)
                        if !draft.sources.isEmpty { sources(draft) }
                        VStack(alignment: .leading, spacing: 3) {
                            label("Also sent")
                            Text(draft.alsoSent).font(.system(size: 12 * zoom)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 14)
                    .frame(maxWidth: 600, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .disabled(sending)
                }
                Hairline()
                footer.frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
            .background(Color(white: scheme == .dark ? 0.13 : 0.985))
            .task {
                try? await Task.sleep(for: .milliseconds(50))
                noteFocused = true
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Send feedback")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if case .failed(let why) = vm.feedbackState {
                Label(why, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12 * zoom)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Label(Self.promise, systemImage: "lock.fill")
                .font(.system(size: 11.5 * zoom)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { vm.cancelFeedback() }
                    .disabled(sending)
                    .help("Esc. Nothing is sent or kept.")
                Button { vm.sendFeedback() } label: {
                    HStack(spacing: 6) {
                        if sending { ProgressView().controlSize(.mini) }
                        Text(sending ? "Sending…" : vm.feedbackState == .editing ? "Send" : "Try Again")
                    }
                }
                .buttonStyle(SendButton(accent: accent))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(sending)
                .help("⌘Return")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private func reasons(_ draft: FeedbackDraft) -> some View {
            FlowLayout(spacing: 6) {
                ForEach(Rating.reasons, id: \.self) { r in
                    let on = draft.reason == r
                    Button { vm.outgoing?.reason = on ? nil : r } label: {
                        Text(r).font(.system(size: 11.5 * zoom)).foregroundStyle(on ? Color.white : Color.primary)
                            .padding(.horizontal, 9).frame(minHeight: 24 * zoom)
                            .background(Capsule().fill(on ? accent : accent.opacity(0.12)))
                            .overlay(Capsule().strokeBorder(accent.opacity(0.25), lineWidth: 0.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).fixedSize()
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.system(size: 11 * zoom, weight: .semibold)).foregroundStyle(.secondary)
    }

    private func field(_ prompt: String, _ key: WritableKeyPath<FeedbackDraft, String>) -> some View {
        TextField(prompt, text: Binding(get: { vm.outgoing?[keyPath: key] ?? "" }, set: { vm.outgoing?[keyPath: key] = FeedbackDraft.cut($0, FeedbackDraft.limit(key)) }), axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: 12.5 * zoom)).tint(accent)
    }

    private func box<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        v().padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(accent.opacity(0.28), lineWidth: 0.5))
    }

    /// One piece of text that can be changed, or taken out whole.
    @ViewBuilder private func part(_ name: String, _ key: WritableKeyPath<FeedbackDraft, String>) -> some View {
        if vm.offered.contains(key) {
            let gone = vm.outgoing?[keyPath: key].trimmed.isEmpty ?? true
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    label(name)
                    Spacer()
                    if gone { Text("Not sent").font(.system(size: 11 * zoom)).foregroundStyle(.secondary) } else {
                        Button("Remove") { vm.outgoing?[keyPath: key] = "" }
                            .buttonStyle(.plain).font(.system(size: 11 * zoom, weight: .medium)).foregroundStyle(accent)
                            .accessibilityLabel("Remove \(name.lowercased())")
                    }
                }
                if !gone { box { field(name, key) } }
            }
        }
    }

    private func sources(_ draft: FeedbackDraft) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            label("Sources")
            ForEach(draft.sources, id: \.url) { s in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        if !s.title.isEmpty { Text(s.title).font(.system(size: 12 * zoom)) }
                        Text(s.url).font(.system(size: 11 * zoom)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { vm.outgoing?.sources.removeAll { $0.url == s.url } } label: { Image(systemName: "xmark").font(.system(size: 9 * zoom, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Remove \(s.title.isEmpty ? s.url : s.title)")
                }
            }
        }
    }
}

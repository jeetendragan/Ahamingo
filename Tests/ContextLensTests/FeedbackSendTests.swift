import AppKit
import SwiftUI
import Testing
import Vision
@testable import ContextLens

/// Sending feedback: what goes, what doesn't, and when. Everything in it is made up.
@MainActor
struct FeedbackSendTests {
    /// A card with a finished answer, looked up from a window whose title and address must stay on the Mac.
    private func card(selection: String? = "the Marlowe Bridge") async throws -> LensViewModel {
        _ = NSApplication.shared
        var c = CapturedContext(appName: "Secret Mail", hoveredWord: nil)
        c.selection = selection
        c.windowTitle = "Offer letter for Robin Vale"
        c.url = "https://mail.example.org/private/42"
        c.pageText = "Dear Robin, your salary will be"
        c.screenshotJPEG = Data([1, 2, 3])
        let vm = LensViewModel()
        vm.begin(.explain, context: c, client: InteractionLogTests.Canned(events: [
            .searchResult(url: "https://example.org/marlowe", title: "Marlowe Bridge"),
            .text("# Marlowe Bridge\n_place · Bridge_\nIt opened in 1913."), .stopped(reason: "end_turn")]))
        for _ in 0..<200 where !vm.canRate { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.canRate)
        return vm
    }
    private func json(_ d: FeedbackDraft) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: d.body()) as? [String: Any]) }
    private func wait(_ yes: @escaping () -> Bool) async throws { for _ in 0..<400 where !yes() { try await Task.sleep(for: .milliseconds(25)) } }

    @Test func sendsWhatTheSheetShowsAndNothingElse() async throws {
        let vm = try await card()
        vm.rate(.down)
        vm.outgoing?.reason = "Wrong facts"
        let d = try #require(vm.outgoing), j = try json(d)
        #expect(Set(j.keys) == ["rating", "reason", "selected", "answer", "sources", "model", "version"])
        #expect(j["selected"] as? String == "the Marlowe Bridge")
        #expect(j["answer"] as? String == d.answer && d.answer == "Marlowe Bridge\nplace · Bridge\nIt opened in 1913.")
        #expect(d.alsoSent == "Thumbs down · Wrong facts · \(d.model) · Ahamingo \(d.version)")
        let all = String(data: try d.body(), encoding: .utf8)!
        for secret in ["Secret Mail", "Offer letter", "mail.example.org", "salary", vm.savedID.uuidString, NSUserName(), Host.current().localizedName ?? "?"] {
            #expect(!all.contains(secret), "\(secret)")
        }
    }

    @Test func aWindowTitleIsNeverOffered() async throws {
        let vm = try await card(selection: nil)
        #expect(vm.subject.contains("Offer letter"))
        vm.rate(.up)
        #expect(vm.outgoing?.selected == "")
        #expect(!String(data: try #require(vm.outgoing).body(), encoding: .utf8)!.contains("Offer letter"))
    }

    @Test func removedAndChangedTextGoesAsShown() async throws {
        let vm = try await card()
        vm.rate(.down)
        vm.outgoing?.selected = ""
        vm.outgoing?.answer = "It opened in [removed]."
        vm.outgoing?.sources = []
        let j = try json(try #require(vm.outgoing))
        #expect(j["selected"] == nil && j["answer"] as? String == "It opened in [removed]." && (j["sources"] as? [Any])?.isEmpty == true)
    }

    @Test func nothingLeavesBeforeSendAndCancelTakesTheThumbBack() async throws {
        let vm = try await card()
        var sent: [FeedbackDraft] = []
        vm.deliver = { sent.append($0) }
        vm.rate(.down)
        #expect(vm.feedbackOpen && vm.rating == .down)
        vm.cancelFeedback()
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.isEmpty && vm.rating == nil && !vm.feedbackOpen && vm.canRate && vm.signals.ratings.isEmpty)
        vm.rate(.up)
        vm.sendFeedback(); vm.sendFeedback()      // a double click
        try await wait { vm.feedbackSent }
        #expect(sent.count == 1 && vm.rating == .up && !vm.canRate)
        vm.rate(.down)                            // once per answer
        #expect(!vm.feedbackOpen && vm.rating == .up)
    }

    @Test func aFailureKeepsWhatWasTypedForAnotherTry() async throws {
        let vm = try await card()
        // Nothing listens there, as when the server is down.
        vm.deliver = { try await FeedbackBox.send($0, to: URL(string: "http://127.0.0.1:9/v1/feedback")!) }
        vm.rate(.down)
        vm.outgoing?.note = "It opened in 1931."
        vm.sendFeedback()
        try await wait { vm.feedbackState != .sending }
        guard case .failed(let why) = vm.feedbackState else { Issue.record("should have failed"); return }
        #expect(why.contains("wasn't sent") && vm.outgoing?.note == "It opened in 1931." && !vm.feedbackSent)
        vm.deliver = { _ in }
        vm.sendFeedback()
        try await wait { vm.feedbackSent }
        #expect(vm.feedbackSent && !vm.feedbackOpen)
    }

    @Test func goesOnlyToOurServerOrThisMac() {
        #expect(FeedbackBox.destination(override: nil, test: false) == FeedbackBox.address)
        #expect(FeedbackBox.destination(override: nil, test: true) == nil)      // tests never reach the real one
        #expect(FeedbackBox.destination(override: "http://127.0.0.1:8941/v1/feedback", test: true)?.port == 8941)
        for bad in ["https://evil.example/v1/feedback", "http://127.0.0.1.evil.example/", "http://192.168.1.4/", "nonsense"] {
            #expect(FeedbackBox.destination(override: bad, test: false) == FeedbackBox.address, "\(bad)")
        }
        #expect(FeedbackBox.address.scheme == "https")
    }

    @Test func longTextIsCutToWhatTheServerTakes() throws {
        let d = FeedbackDraft(rating: .up, selected: String(repeating: "🦩", count: 1500), answer: String(repeating: "x", count: 30_000),
                              sources: (0..<30).map { .init(url: "https://example.org/\($0)", title: "") } + [.init(url: "file:///etc/hosts", title: "")], model: "gemma4:26b")
        #expect(d.selected.utf16.count == 2000 && d.answer.utf16.count == 20_000 && d.sources.count == 20)
        #expect(d.selected.allSatisfy { $0 == "🦩" })
    }

    @Test func theAnswerReadsLikeTheCard() {
        #expect(FeedbackDraft.readable("# Rubin\n_product · GPU_\nBy [Nvidia](https://nvidia.com), snake_case stays.\n- **Ships:** 2 * 3\n") ==
                "Rubin\nproduct · GPU\nBy Nvidia, snake_case stays.\n• Ships: 2 * 3\n")
    }

    // MARK: The real thing, clicked

    /// The real card in a real panel, off the screen: thumb, Cancel, Remove and Send clicked with the mouse where they're
    /// drawn, to the server named by FEEDBACK_URL (feedback-server/e2e.sh starts one on this Mac and looks in its database).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FEEDBACK_URL"] != nil)) func fromTheButtonToTheServer() async throws {
        let url = try #require(FeedbackBox.destination(override: ProcessInfo.processInfo.environment["FEEDBACK_URL"], test: true))
        let vm = try await card()
        vm.deliver = { try await FeedbackBox.send($0, to: url) }
        GlassBackground.withinWindow = true
        let size = NSSize(width: 460, height: 640)
        let panel = makeCardPanel(size: size, glass: true)
        let host = NSHostingView(rootView: LensView(vm: vm, onClose: {}, inWindow: true).frame(width: size.width, height: size.height))
        panel.contentView = host
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        func spin(_ s: Double) { let end = Date().addingTimeInterval(s); while Date() < end { RunLoop.main.run(until: min(end, Date().addingTimeInterval(0.05))) } }
        /// Clicks a point given from the top left, in a run loop turn of its own (see CardSizeTests).
        func click(_ x: CGFloat, _ y: CGFloat) {
            RunLoop.main.perform { MainActor.assumeIsolated {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    panel.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: panel.frame.height - y), modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
                }
            } }
            spin(0.4)
        }
        /// Where some words are drawn: the lowest place, for a button under text that says the same.
        func click(_ words: String, line: Int = 0) throws {
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let ask = VNRecognizeTextRequest()
            ask.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: #require(rep.cgImage)).perform([ask])
            let seen = (ask.results ?? []).compactMap { o in o.topCandidates(1).first.map { ($0, o.boundingBox) } }
            let hits = seen.compactMap { t, _ in t.string.range(of: words).flatMap { try? t.boundingBox(for: $0)?.boundingBox } }.sorted { $0.midY > $1.midY }
            let b = try #require(line < 0 ? hits.last : hits.indices.contains(line) ? hits[line] : nil, "no \(words) in \(seen.map(\.0.string))")
            click(b.midX * host.bounds.width, (1 - b.midY) * host.bounds.height)
        }
        // The thumbs, from the right edge: copy, down, up.
        let down = size.width - 57, up = size.width - 87, top: CGFloat = 16
        spin(0.8)

        click(up, top)
        #expect(vm.rating == .up && vm.feedbackOpen)
        vm.outgoing?.note = "E2E cancelled"
        spin(0.2)
        try click("Cancel", line: -1)
        #expect(vm.rating == nil && !vm.feedbackOpen)

        click(down, top)
        #expect(vm.rating == .down && vm.feedbackOpen)
        try click("Wrong facts")
        #expect(vm.outgoing?.reason == "Wrong facts")
        vm.outgoing?.note = "E2E sent 🦩"
        spin(0.2)
        try click("Remove")          // the first one: what you looked at ("Remove any" is further down)
        #expect(vm.outgoing?.selected == "")
        try click("Send", line: -1)
        for _ in 0..<100 where !vm.feedbackSent && vm.feedbackState != .editing { try await Task.sleep(for: .milliseconds(50)) }
        #expect(vm.feedbackSent, "\(vm.feedbackState)")
    }
}

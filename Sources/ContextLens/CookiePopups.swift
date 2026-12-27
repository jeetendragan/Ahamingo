import AppKit
import WebKit

/// Answers cookie pop-ups in page previews with the fewest cookies the site allows: "reject" where there is one, else only
/// the necessary ones. Where there's nothing to refuse, the notice is closed or hidden. It never picks "accept" by guessing.
///
/// The work is done by DuckDuckGo's autoconsent (Resources/Autoconsent, MPL-2.0, unmodified): a script in every frame of
/// the page, in a JavaScript world of its own that the page can't see or call. It asks us for its settings and the rules
/// for that page, clicks through the pop-up, and says how it went. Nothing is sent anywhere.
@MainActor
final class CookiePopups: NSObject, WKScriptMessageHandler {
    enum Outcome: String { case refused, hidden, failed }

    /// Default on (Settings › Privacy, defaults `rejectCookies`). Read for every page, so a change counts from the next one.
    static var isOn: Bool { UserDefaults.standard.object(forKey: "rejectCookies") == nil || UserDefaults.standard.bool(forKey: "rejectCookies") }

    nonisolated static let world = "ahamingo-cookies"
    private static let handler = "cookiePopups"

    private weak var webView: WKWebView?
    var onOutcome: ((Outcome) -> Void)?
    private var loops = LoopGuard()
    /// How far autoconsent got on the page itself, for `--cookie-test`: "0.4s started, 1.1s cmpDetected Onetrust, …".
    private(set) var trail = ""
    private let began = Date()

    /// Adds the script to a web view's configuration. Call before making the web view, then `attach` it.
    /// nil when the files are missing: pages then simply keep their pop-ups.
    init?(config: WKWebViewConfiguration) {
        guard let script = Self.script, CookieRules.shared != nil else { return nil }
        super.init()
        let world = WKContentWorld.world(name: Self.world)
        // Autoconsent's own bundle talks through these two window functions; this world's `window` isn't the page's.
        let bridge = "window.autoconsentSendMessage = async m => { window.webkit.messageHandlers.\(Self.handler).postMessage(m) };\n"
        config.userContentController.addUserScript(WKUserScript(source: bridge + script, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: false, in: world))
        // The controller keeps its handler; this object only holds the web view weakly, so nothing leaks.
        config.userContentController.add(self, contentWorld: world, name: Self.handler)
    }

    func attach(_ webView: WKWebView) { self.webView = webView }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let type = m["type"] as? String else { return }
        let frame = message.frameInfo
        switch type {
        case "init":
            let url = m["url"] as? String ?? ""
            let on = Self.isOn && loops.allows(webView?.url?.host)
            reply(["type": "initResp", "config": Self.config(enabled: on),
                   "rules": ["autoconsent": [Any](), "compact": on ? CookieRules.shared?.rules(for: url, mainFrame: frame.isMainFrame) ?? [:] : [:]] as [String: Any]],
                  to: frame)
        case "eval":
            // A few rules must call the site's own cookie tool, which only the page's world can see. The code is one of
            // autoconsent's snippets: only its world can send to this handler.
            guard let id = m["id"] as? String, let code = m["code"] as? String else { return }
            webView?.callAsyncJavaScript("try { return !!(await (\(code))) } catch (e) { return false }", arguments: [:],
                                         in: frame, in: .page) { [weak self] result in
                self?.reply(["type": "evalResp", "id": id, "result": (try? result.get()) as? Bool ?? false], to: frame)
            }
        case "optOutResult":
            guard m["result"] as? Bool != true else { return }
            finish(.failed, m)
        case "autoconsentDone":
            loops.handled(webView?.url?.host)
            // "sourcepoint-top" only hides the pop-up, which may be a "consent or pay" wall with no way to refuse. Where
            // there is one, the rule inside the pop-up's own frame reports that itself.
            finish(m["isCosmetic"] as? Bool == true || m["cmp"] as? String == "sourcepoint-top" ? .hidden : .refused, m)
        case "report":
            guard frame.isMainFrame, let state = m["state"] as? [String: Any], let step = state["lifecycle"] as? String,
                  !trail.hasSuffix(step) else { return }
            trail += (trail.isEmpty ? "" : ", ") + String(format: "%.1fs ", Date().timeIntervalSince(began))
                + ((state["detectedCmps"] as? [String] ?? []) + [step]).joined(separator: " ")
        default: break
        }
    }

    private func finish(_ outcome: Outcome, _ m: [String: Any]) {
        lensLog.notice("cookie pop-up: \(outcome.rawValue, privacy: .public) (\(m["cmp"] as? String ?? "-", privacy: .private))")
        onOutcome?(outcome)
    }

    private func reply(_ message: [String: Any], to frame: WKFrameInfo) {
        guard let data = try? JSONSerialization.data(withJSONObject: message), let json = String(data: data, encoding: .utf8) else { return }
        // Not returned to: the promise only settles once the whole pop-up has been dealt with.
        webView?.callAsyncJavaScript("window.autoconsentReceiveMessage(JSON.parse(m)); return true", arguments: ["m": json],
                                     in: frame, in: .world(name: Self.world)) { _ in }
    }

    /// `heuristicMode: reject`: for pop-ups without a rule, press a button only when it clearly says no. The library's
    /// other modes press "OK" or "Accept" when that's all there is.
    static func config(enabled: Bool) -> [String: Any] {
        ["enabled": enabled, "autoAction": "optOut", "isMainWorld": false,
         "enablePrehide": true, "enableCosmeticRules": true, "enableGeneratedRules": true,
         "heuristicMode": "reject", "detectMultipleCmps": true,
         "logs": ["errors": false]]
    }

    // MARK: Files

    /// In the app's Resources; the bare `.build` binary and the tests use the checkout's.
    nonisolated static func file(_ name: String) -> URL? {
        let inApp = Bundle.main.resourceURL?.appendingPathComponent("Autoconsent/\(name)")
        let inCheckout = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/Autoconsent/\(name)").standardizedFileURL
        // Never read a script from outside the signed app when running as one.
        let places = Bundle.main.bundleURL.pathExtension == "app" ? [inApp] : [inApp, inCheckout]
        return places.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static let script: String? = file("autoconsent.js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
}

/// Some sites reload after an answer. If one keeps showing its pop-up again, stop answering instead of reloading forever.
struct LoopGuard {
    private var recent: [(host: String, at: Date)] = []
    static let limit = 2
    static let window: TimeInterval = 20

    mutating func handled(_ host: String?, at now: Date = Date()) {
        guard let host else { return }
        recent.removeAll { now.timeIntervalSince($0.at) > Self.window }
        recent.append((host, now))
    }

    func allows(_ host: String?, at now: Date = Date()) -> Bool {
        recent.filter { $0.host == host && now.timeIntervalSince($0.at) <= Self.window }.count < Self.limit
    }
}

/// Autoconsent's compact rule file: 2,100 rules, most of them for one site. A page is sent only those that could apply.
/// Each rule is an array (3 = address pattern, 4 = where it runs, 5… = steps that point into the shared list of strings).
struct CookieRules {
    static let shared = CookieRules(file: CookiePopups.file("rules.json"))

    private let version: Any
    private let strings: [String]
    private let rules: [[Any]]
    private let patterns: [NSRegularExpression?]
    private let generic: Range<Int>, frame: Range<Int>, specific: Range<Int>
    private let genericStrings: Int, frameStrings: Int

    init?(file: URL?) {
        guard let file, let data = try? Data(contentsOf: file),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = o["v"], let s = o["s"] as? [String], let r = o["r"] as? [[Any]], let index = o["index"] as? [String: Any],
              let gs = index["genericStringEnd"] as? Int, let fs = index["frameStringEnd"] as? Int,
              gs <= s.count, fs <= s.count, r.allSatisfy({ $0.count > 6 }) else { return nil }
        func range(_ key: String) -> Range<Int>? {
            guard let a = index[key] as? [Int], a.count == 2, 0 <= a[0], a[0] <= a[1], a[1] <= r.count else { return nil }
            return a[0]..<a[1]
        }
        guard let g = range("genericRuleRange"), let f = range("frameRuleRange"), let sp = range("specificRuleRange") else { return nil }
        (version, strings, rules, generic, frame, specific, genericStrings, frameStrings) = (v, s, r, g, f, sp, gs, fs)
        patterns = r.map { rule in
            guard let p = rule[3] as? String, !p.isEmpty else { return nil }
            return try? NSRegularExpression(pattern: p)
        }
    }

    func rules(for url: String, mainFrame: Bool) -> [String: Any] {
        if !mainFrame {
            return ["v": version, "s": Array(strings[..<frameStrings]), "r": frame.filter { applies($0, url, mainFrame: false) }.map { rules[$0] }]
        }
        let own = specific.filter { applies($0, url, mainFrame: true) }.map { rules[$0] }
        // Rules point at strings by position, so the ones left out stay as empty places.
        var used = Set<Int>()
        for rule in own { Self.numbers(in: Array(rule[5...]), into: &used) }
        let end = max(genericStrings, (used.filter { $0 < strings.count }.max() ?? -1) + 1)
        let s = (0..<end).map { $0 < genericStrings || used.contains($0) ? strings[$0] : "" }
        return ["v": version, "s": s, "r": generic.map { rules[$0] } + own]
    }

    /// Names of the rules made for this address (for tests).
    func ownRules(for url: String) -> [String] {
        specific.filter { applies($0, url, mainFrame: true) }.compactMap { rules[$0][1] as? String }
    }

    private func applies(_ i: Int, _ url: String, mainFrame: Bool) -> Bool {
        // Two digits: main frame, then frames (2 = both allowed in that place). 1 = frames only; 10, 12, 20, 22 = main only.
        let runs = rules[i][4] as? Int ?? 0
        if mainFrame ? runs == 1 : [10, 12, 20, 22].contains(runs) { return false }
        guard let p = rules[i][3] as? String, !p.isEmpty else { return true }
        return patterns[i]?.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }

    /// Every number in a rule's steps: more than its strings (timeouts too), never fewer.
    private static func numbers(in value: Any, into set: inout Set<Int>) {
        if let a = value as? [Any] { a.forEach { numbers(in: $0, into: &set) } }
        else if let d = value as? [String: Any] { d.values.forEach { numbers(in: $0, into: &set) } }
        else if let n = value as? Int { set.insert(n) }
    }
}

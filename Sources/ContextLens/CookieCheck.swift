import AppKit
import WebKit

/// `ContextLens --cookie-test [folder] [https://site …]`: opens made-up pages with cookie pop-ups in real previews, all at
/// once, and checks what got pressed. With addresses, it opens those instead, says what happened on each and saves pictures
/// to the folder. Nothing is kept: every page has its own throwaway cookies. `-rejectCookies NO` shows the same pages with it off.
@MainActor
enum CookieCheck {
    struct Case {
        let name: String
        let html: String
        /// What `window.pressed` must be, and how the preview must report it.
        let pressed: String
        let outcome: CookiePopups.Outcome?
    }

    private static let text = "<p>We use cookies and similar technologies to personalise content and ads and to analyse our traffic. You can manage your cookie preferences at any time.</p>"
    private static func button(_ id: String, _ label: String) -> String {
        "<button id='\(id)' onclick=\"window.pressed=(window.pressed||'')+'\(id) ';this.closest('.box').remove()\">\(label)</button>"
    }
    private static func bar(_ id: String, _ inside: String) -> String {
        "<div id='\(id)' class=box style='position:fixed;bottom:0;left:0;right:0;padding:20px;background:#eee;z-index:9999'>\(inside)</div>"
    }

    static let cases: [Case] = [
        Case(name: "a pop-up with a reject button", html: bar("some-banner", text + button("yes", "Accept all") + button("no", "Reject all")),
             pressed: "no", outcome: .refused),
        Case(name: "a pop-up that comes late", html: "<div id=late></div><script>setTimeout(()=>{late.innerHTML=`\(bar("later", text + button("yes", "Accept all") + button("no", "Reject all")))`},2500)</script>",
             pressed: "no", outcome: .refused),
        Case(name: "OneTrust, the most common one", html: "<div id=onetrust-consent-sdk>" + bar("onetrust-banner-sdk", text + button("onetrust-accept-btn-handler", "Accept All") + button("onetrust-reject-all-handler", "Reject All")) + "</div>",
             pressed: "onetrust-reject-all-handler", outcome: .refused),
        Case(name: "only an accept button: left alone", html: bar("only-yes", text + button("yes", "Accept all cookies")),
             pressed: "", outcome: nil),
        Case(name: "a sign-up box isn't a cookie pop-up", html: bar("news", "<p>Get our newsletter every Friday.</p>" + button("yes", "Sign up") + button("no", "No thanks")),
             pressed: "", outcome: nil),
        Case(name: "an ordinary page", html: "<h1>Cookies</h1><p>Mix the flour, butter and sugar, then bake for ten minutes.</p>", pressed: "", outcome: nil),
    ]

    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let at = args.firstIndex(of: "--cookie-test") else { return }
        let rest = args[(at + 1)...].prefix { !$0.hasPrefix("-") }
        let sites = rest.filter { $0.hasPrefix("http") }.compactMap(URL.init(string:))
        let folder = rest.first { !$0.hasPrefix("http") }.map { URL(fileURLWithPath: $0) }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let failed = sites.isEmpty ? await madeUp() : await real(sites, folder)
            exit(failed == 0 ? 0 : 1)
        }
        app.run()
    }

    private static func open(_ url: URL, _ i: Int) -> WebCard {
        let web = WebCard(url: url, title: "test", owner: nil, size: NSSize(width: 900, height: 700), dataStore: .nonPersistent(), onClose: { _ in })
        // On screen but all but invisible, and click-through: pages in a window that isn't shown count as hidden and load differently.
        web.panel.alphaValue = 0.01
        web.panel.ignoresMouseEvents = true
        web.panel.setFrameOrigin(NSPoint(x: 40 + i * 10, y: 40))
        web.panel.orderFrontRegardless()
        return web
    }

    private static func madeUp() async -> Int {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ahamingo-cookies-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let webs = cases.enumerated().map { i, c in
            let file = dir.appendingPathComponent("\(i).html")
            try? "<!doctype html><meta charset=utf-8><body style='font:16px sans-serif'><h1>A page</h1>\(c.html)</body>".write(to: file, atomically: true, encoding: .utf8)
            return open(file, i)
        }
        // Long enough for the late one, and for a wrong press on the pages that should be left alone.
        try? await Task.sleep(for: .seconds(14))
        var failed = 0
        for (c, web) in zip(cases, webs) {
            let pressed = ((await web.run("return window.pressed || ''")) as? String ?? "?").trimmingCharacters(in: .whitespaces)
            let leaked = (await web.run("return typeof window.autoconsentReceiveMessage + typeof window.autoconsentSendMessage")) as? String
            let ok = pressed == c.pressed && web.state.cookies == c.outcome && leaked == "undefinedundefined"
            if !ok { failed += 1 }
            print(ok ? "ok  " : "FAIL", c.name, "→ pressed:", pressed.isEmpty ? "nothing" : pressed, "·", web.state.cookies?.rawValue ?? "no report", leaked == "undefinedundefined" ? "" : "· visible to the page")
            web.panel.close()
        }
        print(failed == 0 ? "all \(cases.count) passed" : "\(failed) of \(cases.count) failed")
        return failed
    }

    private static func real(_ sites: [URL], _ folder: URL?) async -> Int {
        let webs = sites.enumerated().map { open($1, $0) }
        try? await Task.sleep(for: .seconds(25))
        for (site, web) in zip(sites, webs) {
            let cookies = (await web.run("return document.cookie.split(';').filter(c => c.trim()).length")) as? Int ?? -1
            print(site.host ?? "-", "→", web.state.cookies?.rawValue ?? "no report", "· cookies the page can read:", cookies, "·", (await web.run("return document.visibilityState")) as? String ?? "?", web.state.error.map { "· \($0)" } ?? "")
            print("   ", web.cookies?.trail ?? "")
            if let folder, let tiff = await web.snapshot()?.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) {
                try? png.write(to: folder.appendingPathComponent("\(site.host ?? "site").jpg"))
            }
        }
        return 0
    }
}

import AppKit
import CryptoKit
import SwiftUI

// Updates. When it opens and then once a day, Ahamingo asks GitHub for one small file, update.json, and shows a dot on the menu bar icon when it
// names a newer version. Nothing is downloaded or changed until the person clicks Update.
//
// An update is installed only when all of this holds, checked here and not by the server:
// - update.json is signed with our update key. The private half never leaves the maker's Keychain (Scripts/update.sh).
// - The download has exactly the size and SHA-256 that the signed file names.
// - The app inside is intact, has our bundle ID, and is signed with our certificate. The same certificate is also what makes
//   macOS keep the permissions people gave.
// - It really is the newer version it says it is, so an old, signed release can't be passed off as an update.
//
// Not Sparkle: loading its framework in an app without an Apple team ID needs library validation switched off, and that's
// what keeps other programs' code out of Ahamingo (and away from the keys, see Keys/main.swift).

/// What update.json says about the newest version.
struct Update: Codable, Equatable {
    var version: String, build: Int
    var minOS: String
    var url: URL, size: Int, sha256: String
    var notes: [String]
    /// SHA-1 of the certificate the new app is signed with, only when it changes (say, to one from Apple).
    var signer: String?
}

enum UpdateError: LocalizedError, Equatable {
    case badFeed, badSignature, badDownload, badApp(String), cantReplace(String), offline
    var errorDescription: String? {
        switch self {
        case .offline: "Couldn't reach GitHub. Check your connection and try again."
        case .badFeed, .badSignature: "The update information couldn't be verified, so nothing was changed."
        case .badDownload, .badApp: "The download couldn't be verified, so nothing was changed."
        case .cantReplace: "Ahamingo couldn't replace itself, so nothing was changed. You can install the new version by hand."
        }
    }
}

/// update.json: the signed words and their signature, in one file so they can't get out of step.
enum UpdateFeed {
    private struct Envelope: Codable { var update: Data, signature: Data }

    static func read(_ data: Data, key: String) throws -> Update {
        guard data.count < 64_000, let e = try? JSONDecoder().decode(Envelope.self, from: data) else { throw UpdateError.badFeed }
        guard let raw = Data(base64Encoded: key), let k = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              k.isValidSignature(e.signature, for: e.update) else { throw UpdateError.badSignature }
        guard let u = try? JSONDecoder().decode(Update.self, from: e.update) else { throw UpdateError.badFeed }
        return u
    }

    static func isNewer(_ u: Update, than build: Int, os: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        let need = u.minOS.split(separator: ".").map { Int($0) ?? 0 } + [0, 0]
        return u.build > build && (os.majorVersion, os.minorVersion) >= (need[0], need[1])
    }
}

/// Checking a downloaded app and putting it in place of the running one.
enum UpdateInstaller {
    /// Unpacks the zip into `stage` and returns the app in it, once everything about it is right.
    static func unpack(_ zip: URL, for u: Update, bundleID: String, signer: String, into stage: URL) throws -> URL {
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        guard data.count == u.size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == u.sha256.lowercased()
        else { throw UpdateError.badDownload }

        let out = stage.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, out.path]
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        let found = (try? FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)) ?? []
        guard p.terminationStatus == 0, found.count == 1, let app = found.first, app.pathExtension == "app"
        else { throw UpdateError.badApp("unexpected contents") }

        try check(app, bundleID: bundleID, signer: u.signer ?? signer)
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleVersion"] as? String == String(u.build), info?["CFBundleShortVersionString"] as? String == u.version
        else { throw UpdateError.badApp("not the version it was said to be") }
        return app
    }

    /// Intact, ours, and signed with that certificate.
    static func check(_ app: URL, bundleID: String, signer: String) throws {
        guard signer.count == 40, signer.allSatisfy(\.isHexDigit) else { throw UpdateError.badApp("no signer") }
        var code: SecStaticCode?, req: SecRequirement?
        let rule = "identifier \"\(bundleID)\" and certificate leaf = H\"\(signer)\""
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess, let req
        else { throw UpdateError.badApp("not signed") }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(code, flags, req)
        guard status == errSecSuccess else { throw UpdateError.badApp("signature \(status)") }
    }

    /// SHA-1 of the certificate this program is signed with; nil without one.
    static func ownSigner() -> String? {
        var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let leaf = ((info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first else { return nil }
        return Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
    }

    /// Swaps the two in one step, so there's never a moment without a whole app. The old one ends up where the new one was.
    static func swap(_ new: URL, with app: URL) throws {
        guard renamex_np(new.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.cantReplace(String(cString: strerror(errno)))
        }
    }

    /// Waits for this program to quit, opens the new one and clears up. If it won't open, the old one comes back.
    static func reopen(_ app: URL, old: URL, stage: URL, arguments: [String]) throws {
        let script = """
        pid=$1; app=$2; old=$3; stage=$4; shift 4
        n=0; while kill -0 "$pid" 2>/dev/null; do n=$((n+1)); [ $n -gt 300 ] && exit 1; sleep 0.2; done
        if /usr/bin/open "$app" --args "$@"; then rm -rf "$stage"
        else mv "$app" "$stage/failed.app" && mv "$old" "$app" && /usr/bin/open "$app"; fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "ahamingo-update", String(ProcessInfo.processInfo.processIdentifier), app.path, old.path, stage.path] + arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }
}

/// Asks once a day, keeps what it found, and does the update when told to.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    static let page = URL(string: "https://github.com/jeetendragan/Ahamingo/releases/latest")!
    /// The public half of the update key. The private half is only in the maker's Keychain (Scripts/update.sh).
    nonisolated static let key = "wrOAOPSElMJD3RwEy9ml1yRenwJGs+JKOItlxzBNJiY="
    /// The certificate releases are signed with. Copies people build themselves have another, or none, and don't update.
    nonisolated static let signer = "fd91a1be72ebe622473a63eb4445e3b4ce90b270"

    struct Source {
        var feed = URL(string: "https://github.com/jeetendragan/Ahamingo/releases/latest/download/update.json")!
        var key = Updater.key
        var signer = Updater.signer
        var bundleID = "com.jeet.ContextLens"
        var app = Bundle.main.bundleURL
        var build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        var relaunch = ["-updated", "YES"]

        /// A trial build (`TRIAL=1`, Scripts/update-trial.sh) takes its updates from a folder on this Mac, named with a
        /// throwaway key in its signed Info.plist. Other builds don't contain this.
        static var usual: Source {
            var s = Source()
            #if ACCHA_UPDATE_TRIAL
            let info = Bundle.main.infoDictionary ?? [:]
            s.feed = URL(fileURLWithPath: info["TrialFeed"] as? String ?? "/none")
            s.key = info["TrialKey"] as? String ?? ""
            s.bundleID = Bundle.main.bundleIdentifier ?? ""
            #endif
            return s
        }
    }

    /// Everything came through. (Files on this Mac, in trials, have no status.)
    nonisolated static func arrived(_ r: URLResponse) -> Bool {
        #if ACCHA_UPDATE_TRIAL
        if r.url?.isFileURL == true { return true }
        #endif
        return (r as? HTTPURLResponse)?.statusCode == 200
    }
    nonisolated static func safe(_ u: URL) -> Bool {
        #if ACCHA_UPDATE_TRIAL
        if u.isFileURL { return true }
        #endif
        return u.scheme == "https" || TestRun.active
    }

    enum Phase: Equatable { case idle, checking, installing }
    @Published private(set) var available: Update?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var seen = UserDefaults.standard.string(forKey: "updateSeen")
    /// "Later" puts the notices away for a week, or until a newer version, and the dot on cards' flamingo.
    /// The dots on the menu line, the window's small button and in Settings stay.
    @Published private(set) var later = UserDefaults.standard.string(forKey: "updateLater")
    private var laterAt = UserDefaults.standard.object(forKey: "updateLaterAt") as? Date ?? .distantPast
    static let snooze: TimeInterval = 7 * 86_400
    let source: Source
    private var timer: Timer?
    /// An answer is being written somewhere. Set by the app delegate.
    var answering: () -> Bool = { false }
    /// Something is typed in a box and not sent.
    var unsent: () -> Bool = { false }
    private var stripAt = UserDefaults.standard.object(forKey: "updateStripAt") as? Date ?? .distantPast

    init(source: Source = .usual) {
        self.source = source
        #if ACCHA_UPDATE_TRIAL
        // Someone trying it out sees every notice again each time the app opens.
        for k in ["updateSeen", "updateLater", "updateLaterAt", "updateStripAt", "updateAnnounced"] { UserDefaults.standard.removeObject(forKey: k) }
        (seen, later, laterAt, stripAt) = (nil, nil, .distantPast, .distantPast)
        #endif
    }

    /// Releases only: not tests, not copies people build themselves.
    lazy var enabled = !source.key.isEmpty && !TestRun.active && UpdateInstaller.ownSigner() == source.signer
    /// The dot shows until the menu has been opened once for this version. The menu line stays.
    var dot: Bool { available != nil && available?.version != seen }

    /// The words about a waiting update, in cards and the main window.
    var notice: Update? {
        guard let u = available, u.version != later || abs(laterAt.timeIntervalSinceNow) > Self.snooze else { return nil }
        return u
    }
    /// One card a day gets the words; true for the card that asks first.
    func takeStrip(at now: Date = Date()) -> Bool {
        guard notice != nil, abs(now.timeIntervalSince(stripAt)) > 86_400 else { return false }
        stripAt = now
        UserDefaults.standard.set(now, forKey: "updateStripAt")
        return true
    }
    func markLater(at now: Date = Date()) {
        laterAt = now
        later = available?.version
        UserDefaults.standard.set(later, forKey: "updateLater")
        UserDefaults.standard.set(now, forKey: "updateLaterAt")
    }

    /// "Update available" is said once for each version, soon after it's found, unless the person has already seen it.
    var unannounced: Bool { dot && phase == .idle && available?.version != UserDefaults.standard.string(forKey: "updateAnnounced") }
    func markAnnounced() { UserDefaults.standard.set(available?.version, forKey: "updateAnnounced") }

    nonisolated static var automatic: Bool { UserDefaults.standard.object(forKey: "checkForUpdates") as? Bool ?? true }

    func start() {
        guard enabled, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer?.tolerance = 600
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.checkIfDue() }
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: "updateChecked") as? Date ?? .distantPast
        // `available` isn't kept between launches, so a launch always asks once.
        // Not during the first setup.
        guard Tour.done, Self.automatic, phase == .idle, !asked || abs(last.timeIntervalSinceNow) > 86_400 else { return }
        Task { try? await check() }
    }
    private var asked = false

    func markSeen() {
        guard let v = available?.version, seen != v else { return }
        seen = v
        UserDefaults.standard.set(v, forKey: "updateSeen")
    }

    func check() async throws {
        guard phase == .idle else { return }
        phase = .checking
        defer { phase = .idle }
        let (data, answer) = try await Self.get { try await Self.session.data(for: Self.request(self.source.feed)) }
        guard Self.arrived(answer) else { throw UpdateError.offline }
        let u = try UpdateFeed.read(data, key: source.key)
        asked = true
        UserDefaults.standard.set(Date(), forKey: "updateChecked")
        available = UpdateFeed.isNewer(u, than: source.build) ? u : nil
    }

    /// Downloads, checks and swaps in the new version, then quits so it can open.
    func install() async throws {
        guard phase == .idle, let u = available else { return }
        phase = .installing
        defer { phase = .idle }
        let app = source.app
        // macOS runs a freshly downloaded app that was never moved from a hidden read-only copy.
        guard !app.path.contains("/AppTranslocation/") else { throw UpdateError.cantReplace("translocated") }
        guard Self.safe(u.url) else { throw UpdateError.badFeed }

        // A private folder on the app's own disk, so the swap is a rename.
        let stage: URL
        do { stage = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) }
        catch { throw UpdateError.cantReplace(error.localizedDescription) }
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: stage) } }

        let (file, answer) = try await Self.get { try await Self.session.download(for: Self.request(u.url)) }
        let zip = stage.appendingPathComponent("update.zip")
        try FileManager.default.moveItem(at: file, to: zip)
        guard Self.arrived(answer) else { throw UpdateError.offline }
        let s = source
        let new = try await Task.detached {
            try UpdateInstaller.unpack(zip, for: u, bundleID: s.bundleID, signer: s.signer, into: stage)
        }.value
        // Quitting would cut off an answer that's being written.
        for _ in 0..<240 where answering() { try await Task.sleep(for: .milliseconds(500)) }
        try UpdateInstaller.swap(new, with: app)
        do { try UpdateInstaller.reopen(app, old: new, stage: stage, arguments: s.relaunch) }
        catch {
            try? UpdateInstaller.swap(new, with: app)
            throw UpdateError.cantReplace(error.localizedDescription)
        }
        keep = true
        lensLog.notice("update: installed \(u.version, privacy: .public)")
        NSApp.terminate(nil)
    }

    // MARK: Asking GitHub

    /// No cookies and nothing stored between requests.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    /// The usual headers would give away the macOS version and the person's languages. These are the same for everyone.
    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        r.setValue("Ahamingo", forHTTPHeaderField: "User-Agent")
        r.setValue("en", forHTTPHeaderField: "Accept-Language")
        r.setValue("*/*", forHTTPHeaderField: "Accept")
        return r
    }

    private static func get<T>(_ go: () async throws -> T) async throws -> T {
        do { return try await go() } catch {
            lensLog.notice("update: \(error.localizedDescription, privacy: .public)")
            throw UpdateError.offline
        }
    }

    // MARK: Talking to the person (only after they clicked)

    /// The menu line, the Settings button and the pill in the window.
    /// `asking: false` where the choice was already spelled out; it still asks when something would be lost.
    func clicked(asking: Bool = true) {
        guard phase == .idle else { return }
        Task {
            do {
                if available == nil { try await check() }
                guard let u = available else {
                    return say("Ahamingo is up to date", "You have the newest version.")
                }
                markSeen()
                if asking || unsent() || !Self.saving { guard ask(u) else { return markLater() } }
                try await install()
            } catch {
                lensLog.error("update: \(String(describing: error), privacy: .public)")
                failed(error)
            }
        }
    }

    nonisolated static var saving: Bool { UserDefaults.standard.object(forKey: "saveCards") as? Bool ?? true }

    static func words(for u: Update, saving: Bool = Updater.saving) -> String {
        u.notes.map { "• " + $0 }.joined(separator: "\n") + (u.notes.isEmpty ? "" : "\n\n")
            + "Ahamingo checks that the update really comes from us before installing it. Then it closes and opens again. "
            + (saving ? "Your settings and saved chats stay." : "Your settings stay, but open cards close and their chats are lost.")
    }

    private static func question(_ u: Update) -> NSAlert {
        let a = NSAlert()
        a.icon = FlamingoArt.iconImage
        a.messageText = "Update to Ahamingo \(u.version)?"
        a.informativeText = words(for: u)
        a.addButton(withTitle: "Update")
        a.addButton(withTitle: "Later")
        return a
    }

    private func ask(_ u: Update) -> Bool {
        // Back to the app the card belongs to afterwards, so the card is still there to read.
        let before = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        let yes = Self.question(u).runModal() == .alertFirstButtonReturn
        if let before, before != .current { before.activate() }
        return yes
    }

    private func say(_ title: String, _ text: String) {
        let a = NSAlert()
        a.icon = FlamingoArt.iconImage
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    private func failed(_ error: Error) {
        let a = NSAlert()
        a.icon = FlamingoArt.iconImage
        a.messageText = available == nil ? "Couldn't check for updates" : "Couldn't update Ahamingo"
        a.informativeText = (error as? UpdateError)?.errorDescription ?? error.localizedDescription
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Open Download Page")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(Self.page) }
    }

    /// For drawing Settings and the menu offscreen, and tests.
    func pretend(_ u: Update?) { enabled = true; available = u; seen = nil; later = nil; stripAt = .distantPast }
    static let sample = Update(version: "1.0.5", build: 6, minOS: "14.0", url: page, size: 0, sha256: "",
                               notes: ["Previews keep the cited passage highlighted.", "Answers say when they used the web as well as your page."])
}

// MARK: - Where it shows

/// Small dot on the menu bar icon.
@MainActor enum UpdateDot {
    /// For the menu's "Update to…" line.
    static let image: NSImage = {
        let i = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { r in
            Brand.mark.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        i.isTemplate = false
        return i
    }()

    /// The same dot in our own windows.
    struct Mark: View {
        var body: some View { Circle().fill(Color(nsColor: Brand.mark)).frame(width: 6, height: 6).accessibilityHidden(true) }
    }

    static func show(_ on: Bool, on button: NSStatusBarButton) {
        let id = NSUserInterfaceItemIdentifier("updateDot")
        button.subviews.filter { $0.identifier == id }.forEach { $0.removeFromSuperview() }
        button.setAccessibilityHelp(on ? "An update is available" : nil)
        guard on else { return }
        let v = Dot(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
        v.identifier = id
        button.addSubview(v)
        v.place()
    }

    static func say(_ words: String, on button: NSStatusBarButton) {
        button.title = " " + words
        button.imagePosition = .imageLeading
    }

    final class Dot: NSView {
        override func draw(_ dirtyRect: NSRect) {
            Brand.mark.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go to the icon
        /// The button grows and shrinks when words come and go beside the icon.
        override func resize(withOldSuperviewSize oldSize: NSSize) { place() }
        func place() {
            guard let b = superview as? NSButton else { return }
            // Beside words, the icon isn't in the middle.
            let icon = b.title.isEmpty ? b.bounds : (b.cell as? NSButtonCell)?.imageRect(forBounds: b.bounds) ?? b.bounds
            setFrameOrigin(NSPoint(x: icon.midX + 5, y: b.isFlipped ? 3 : b.bounds.height - frame.height - 3))
        }
    }
}

/// Ahamingo's mark in a card's or the menu's box. While an update waits it has a small dot, and a click on it asks about
/// the update; the card stays where it is.
struct UpdateMark<Mark: View>: View {
    @ObservedObject var updater = Updater.shared
    @ViewBuilder let mark: Mark
    var body: some View {
        if let u = updater.notice {
            Button { updater.clicked() } label: {
                mark.overlay(alignment: .topTrailing) {
                    UpdateDot.Mark().offset(x: 2, y: -1)
                }
                .contentShape(Rectangle().inset(by: -5))
            }
            .buttonStyle(.plain)
            .help("Update to \(u.version)…")
            .accessibilityLabel("Update to \(u.version)")
        } else { mark }
    }
}

/// Above a finished card's box, on one card a day: a new version, what's best about it, and that it's checked.
/// Gone for good from a card once someone types in it, so the card doesn't jump.
struct UpdateStrip: View {
    /// The answer is finished and the box is free.
    let ready: Bool
    let typing: Bool
    @ObservedObject var updater = Updater.shared
    @State private var mine = false
    @State private var gone = false
    @Environment(\.colorScheme) private var scheme

    private var turn: Bool { ready && !typing && updater.notice != nil }

    var body: some View {
        VStack(spacing: 0) {
            if mine, !gone, turn, let u = updater.notice {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        UpdateDot.Mark()
                        Text("Ahamingo \(u.version) is available").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 4)
                        Button(updater.phase == .installing ? "Updating…" : "See What's New…") { updater.clicked() }
                            .controlSize(.small).disabled(updater.phase != .idle)
                        Button { updater.markLater() } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 18, height: 18).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Later").accessibilityLabel("Later")
                    }
                    if let first = u.notes.first { Text(first).font(.system(size: 11.5)).lineLimit(1) }
                    Text("Ahamingo checks it really comes from us before installing.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.045)))
                .padding(.horizontal, 12).padding(.top, 6)
            }
        }
        .onChange(of: turn, initial: true) { _, on in if on, !mine, !gone { mine = updater.takeStrip() } }
        .onChange(of: typing) { _, on in if on { gone = true } }
    }
}

/// On the main window's first page, under the box: what's new, that it's safe, and the choice.
struct UpdateNotice: View {
    /// A short window has room for one line of what's new.
    let short: Bool
    @ObservedObject var updater = Updater.shared

    var body: some View {
        if let u = updater.notice {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    UpdateDot.Mark()
                    Text("Ahamingo \(u.version) is available").font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    Button("Later") { updater.markLater() }
                    Button(updater.phase == .installing ? "Updating…" : "Update and Reopen") { updater.clicked(asking: false) }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small).disabled(updater.phase != .idle)
                ForEach(u.notes.prefix(short ? 1 : 2), id: \.self) { Text($0).font(.system(size: 12)).lineLimit(1) }
                Text("Ahamingo checks that the update really comes from us, then closes and opens again. Your settings and saved chats stay.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: 556)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
        }
    }
}

/// The main window's corner, also for people whose menu bar icon is hidden: a small button beside a chat, and on the first
/// page once the notice was put away.
struct UpdateCorner: View {
    @ObservedObject var updater = Updater.shared
    let first: Bool
    var body: some View {
        Group { if !first || updater.notice == nil { UpdatePill() } }
            .padding(.trailing, 14).padding(.top, 5)
    }
}

struct UpdatePill: View {
    @ObservedObject var updater = Updater.shared
    var body: some View {
        if let u = updater.available {
            Button { updater.clicked() } label: {
                HStack(spacing: 6) {
                    UpdateDot.Mark()
                    Text(updater.phase == .installing ? "Updating…" : "Update to \(u.version)")
                }
                    .font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.tint.opacity(0.12))).contentShape(Capsule())
            }
            .buttonStyle(.plain).foregroundStyle(.tint).disabled(updater.phase != .idle)
        }
    }
}

/// The version and the one setting, in Settings › General.
struct UpdateRows: View {
    @ObservedObject var updater = Updater.shared
    @AppStorage("checkForUpdates") private var automatic = true
    var body: some View {
        if updater.enabled {
            Toggle(isOn: $automatic) {
                Text("Check for updates")
                Text("Asks GitHub when Ahamingo opens and once a day. Nothing is installed until you say so.")
            }
            LabeledContent {
                Button(label) { updater.clicked() }.disabled(updater.phase != .idle)
            } label: {
                HStack(spacing: 6) {
                    if updater.available != nil { UpdateDot.Mark() }
                    Text(updater.available.map { "Ahamingo \($0.version) is available" } ?? "Updates")
                }
            }
        }
    }
    private var label: String {
        switch updater.phase {
        case .checking: "Checking…"
        case .installing: "Updating…"
        case .idle: updater.available == nil ? "Check Now" : "Update…"
        }
    }
}

// MARK: - Trying it for real

extension Updater {
    /// `ContextLens --render-update <folder> [dark]`: everything a waiting update looks like, drawn offscreen.
    static func renderIfAsked() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--render-update"), i + 1 < a.count else { return }
        let dir = URL(fileURLWithPath: a[i + 1], isDirectory: true), dark = a.contains("dark")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        CardHistory.shared.showOnly(HistorySamples.all)
        let u = sample
        shared.pretend(u)
        func save(_ v: NSView, _ name: String) {
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        func window(_ v: NSView) -> NSWindow {
            let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.appearance = app.appearance
            w.contentView = v
            return w
        }
        for (name, s, width, height) in [("settings", SettingsSection.general, 960.0, 660.0), ("window", .chats, 960, 660), ("window-small", .chats, 800, 560)] {
            let host = NSHostingView(rootView: SettingsView(initial: s).frame(width: width, height: height)
                .environment(\.colorScheme, dark ? .dark : .light).environment(\.controlActiveState, .key))
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            let w = window(host)
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            save(host, name)
            w.contentView = nil
        }
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 24)), button = NSStatusBarButton(frame: NSRect(x: 14, y: 1, width: 32, height: 22))
        button.image = FlamingoArt.menuBarImage()
        button.isBordered = false
        UpdateDot.show(true, on: button)
        bar.addSubview(button)
        let w = window(bar)
        save(bar, "menubar")
        UpdateDot.say("Update available", on: button)
        bar.frame.size.width = 190
        button.frame.size.width = button.intrinsicContentSize.width + 8
        UpdateDot.show(true, on: button)
        save(bar, "menubar-words")
        w.contentView = nil
        let alert = question(u)
        alert.layout()
        if let v = alert.window.contentView { save(v, "question") }
        exit(0)
    }
}

/// Test builds only (`HOOKS=1`): a copy updates itself from a pretend feed, without showing anything. Scripts/update-test.sh drives it.
@MainActor enum UpdateTest {
    static func runIfAsked() {
        #if ACCHA_HOOKS || ACCHA_UPDATE_TRIAL
        let a = CommandLine.arguments
        func note(_ s: String, _ path: String) {
            let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            try? (old + s + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        if let i = a.firstIndex(of: "--update-done"), i + 1 < a.count {
            note("running \(version)", a[i + 1])
            exit(0)
        }
        var s = Updater.Source.usual
        let out: String
        if let i = a.firstIndex(of: "--update-trial"), i + 1 < a.count {
            // A trial's own updates, one after the other, without the clicks.
            out = a[i + 1]
            s.relaunch = ["--update-trial", out]
        } else if let i = a.firstIndex(of: "--update-test"), i + 3 < a.count, let feed = URL(string: a[i + 1]) {
            out = a[i + 3]
            s.feed = feed
            s.key = a[i + 2]
            s.bundleID = Bundle.main.bundleIdentifier ?? ""
            s.relaunch = ["--update-done", out]
        } else { return }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let u = Updater(source: s)
        note("started \(version)", out)
        Task {
            do {
                try await u.check()
                note("found \(u.available?.version ?? "nothing")", out)
                try await u.install()
                if u.available == nil { exit(0) }
            } catch { note("refused \(error)", out); exit(1) }
        }
        NSApplication.shared.run()
        #endif
    }
}

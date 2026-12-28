import CryptoKit
import Foundation
import Testing
@testable import ContextLens

@Suite struct UpdaterTests {
    private let key = Curve25519.Signing.PrivateKey()
    private var pub: String { key.publicKey.rawRepresentation.base64EncodedString() }
    private func update(_ build: Int = 9, minOS: String = "14.0") -> Update {
        Update(version: "1.0.9", build: build, minOS: minOS, url: URL(string: "https://example.com/a.zip")!, size: 3, sha256: "00", notes: ["Faster"])
    }
    private func feed(_ u: Update, by k: Curve25519.Signing.PrivateKey) throws -> Data {
        let words = try JSONEncoder().encode(u)
        return try JSONEncoder().encode(["update": words, "signature": k.signature(for: words)])
    }

    @Test func readsWhatWeSigned() throws {
        #expect(try UpdateFeed.read(feed(update(), by: key), key: pub) == update())
    }

    @Test func refusesAnyoneElse() throws {
        #expect(throws: UpdateError.badSignature) { try UpdateFeed.read(feed(update(), by: .init()), key: pub) }
        #expect(throws: UpdateError.badSignature) { try UpdateFeed.read(feed(update(), by: key), key: "") }
        // One changed word under an honest signature.
        var parts = try JSONDecoder().decode([String: Data].self, from: feed(update(), by: key))
        parts["update"] = try JSONEncoder().encode(update(10))
        #expect(throws: UpdateError.badSignature) { try UpdateFeed.read(JSONEncoder().encode(parts), key: pub) }
        #expect(throws: UpdateError.badFeed) { try UpdateFeed.read(Data("<html>".utf8), key: pub) }
    }

    @Test func onlyNewerOnesThatRunHere() {
        let os = OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0)
        #expect(UpdateFeed.isNewer(update(9), than: 8, os: os))
        #expect(!UpdateFeed.isNewer(update(9), than: 9, os: os))
        #expect(!UpdateFeed.isNewer(update(8), than: 9, os: os))
        #expect(!UpdateFeed.isNewer(update(minOS: "16.0"), than: 8, os: os))
        #expect(!UpdateFeed.isNewer(update(minOS: "15.3"), than: 8, os: os))
        #expect(UpdateFeed.isNewer(update(minOS: "15.2"), than: 8, os: os))
    }

    /// The README says the check tells GitHub nothing about you.
    @MainActor @Test func theRequestIsTheSameForEveryone() {
        let r = Updater.request(Updater.Source().feed)
        #expect(r.allHTTPHeaderFields == ["User-Agent": "Ahamingo", "Accept-Language": "en", "Accept": "*/*"])
        #expect(r.url?.query == nil && r.httpBody == nil && r.url?.scheme == "https")
    }

    @MainActor @Test func theDotGoesOnceSeen() {
        let old = UserDefaults.standard.string(forKey: "updateSeen")
        defer { UserDefaults.standard.set(old, forKey: "updateSeen") }
        let u = Updater()
        #expect(!u.enabled)   // tests never ask GitHub
        u.pretend(update())
        #expect(u.dot)
        u.markSeen()
        #expect(!u.dot && u.available != nil)
    }

    @MainActor @Test func saidOncePerVersion() {
        let old = UserDefaults.standard.string(forKey: "updateAnnounced")
        defer { UserDefaults.standard.set(old, forKey: "updateAnnounced") }
        UserDefaults.standard.removeObject(forKey: "updateAnnounced")
        let u = Updater()
        #expect(!u.unannounced)
        u.pretend(update())
        #expect(u.unannounced)
        u.markAnnounced()
        #expect(!u.unannounced && u.dot)
        var next = update()
        next.version = "1.0.10"
        u.pretend(next)
        #expect(u.unannounced)
    }

    @MainActor @Test func laterPutsTheNoticeAwayForAWeek() {
        let d = UserDefaults.standard, old = (d.object(forKey: "updateLater"), d.object(forKey: "updateLaterAt"))
        defer { d.set(old.0, forKey: "updateLater"); d.set(old.1, forKey: "updateLaterAt") }
        let u = Updater()
        #expect(u.notice == nil)
        u.pretend(update())
        u.markSeen()
        #expect(u.notice != nil)   // opening the menu bar menu doesn't put it away
        u.markLater()
        #expect(u.notice == nil && u.available != nil)   // the dots stay
        u.markLater(at: Date().addingTimeInterval(-Updater.snooze - 60))
        #expect(u.notice != nil)
        u.markLater()
        u.pretend(Updater.sample)
        #expect(u.notice != nil)
        #expect(Updater.words(for: update(), saving: true).contains("saved chats stay"))
        #expect(Updater.words(for: update(), saving: false).contains("chats are lost"))
    }

    @MainActor @Test func oneCardADaySaysIt() {
        let d = UserDefaults.standard, old = d.object(forKey: "updateStripAt")
        defer { d.set(old, forKey: "updateStripAt") }
        let u = Updater(), now = Date()
        #expect(!u.takeStrip(at: now))   // nothing waiting
        u.pretend(update())
        #expect(u.takeStrip(at: now))
        #expect(!u.takeStrip(at: now.addingTimeInterval(3600)))
        #expect(u.takeStrip(at: now.addingTimeInterval(90_000)))
    }
}

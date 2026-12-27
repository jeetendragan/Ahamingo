import AppKit
import Testing
@testable import ContextLens

/// Right-click › Ask Ahamingo: what macOS hands over, and where the menu then reads.
@MainActor @Suite struct RightClickTests {
    @Test func readsTheTextMacOSHandsOver() {
        let pb = NSPasteboard(name: .init("ahamingo-right-click-test"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        #expect(RightClick.text(from: pb) == nil)
        pb.setString("  \n ", forType: .string)
        #expect(RightClick.text(from: pb) == nil)
        pb.clearContents()
        pb.setString(" photosynthesis\n", forType: .string)
        #expect(RightClick.text(from: pb) == "photosynthesis")
    }

    @Test func readsAroundTheSelectionNotTheMenuItem() {
        let sel = CGRect(x: 100, y: 100, width: 200, height: 40)
        #expect(RightClick.readingPoint(pointer: CGPoint(x: 150, y: 110), selection: sel) == CGPoint(x: 150, y: 110))
        #expect(RightClick.readingPoint(pointer: CGPoint(x: 320, y: 400), selection: sel) == CGPoint(x: 200, y: 120))
        #expect(RightClick.readingPoint(pointer: CGPoint(x: 320, y: 400), selection: nil) == CGPoint(x: 320, y: 400))
    }

    @Test func forgetsWhatTheMenuCovered() {
        var c = CapturedContext()
        c.selection = "photosynthesis"; c.hoveredWord = "Subscribe"; c.elementText = "Subscribe now"
        c.linkURL = URL(string: "https://example.com"); c.pageText = "A page about plants"
        RightClick.forgetPointer(&c)
        #expect(c.selection == "photosynthesis" && c.pageText == "A page about plants")
        #expect(c.hoveredWord == nil && c.elementText == nil && c.linkURL == nil)
    }

    /// The menu item's name, message and handler have to match, or macOS shows an item that does nothing.
    @Test func infoPlistMatchesTheHandler() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plist = try #require(NSDictionary(contentsOf: root.appendingPathComponent("Resources/Info.plist")))
        let service = try #require((plist["NSServices"] as? [[String: Any]])?.first)
        #expect((service["NSMenuItem"] as? [String: String])?["default"] == "Ask Ahamingo")
        let message = try #require(service["NSMessage"] as? String)
        #expect(RightClick.instancesRespond(to: Selector("\(message):userData:error:")))
    }
}

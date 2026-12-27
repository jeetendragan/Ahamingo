import AppKit
import Testing
@testable import ContextLens

/// Suites that change the one list of saved chats take turns.
@Suite(.serialized) enum SharedChats {}

extension SharedChats { @MainActor @Suite struct MainScreenTests {
    /// Answers after a moment and keeps what it was sent.
    private final class Canned: LLMClient, @unchecked Sendable {
        let model = "canned"
        var systems: [String] = [], asked: [String] = []
        var wait = 0
        func stream(system: String, messages: [[String: Any]], overrides: [String: Any],
                    onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
            systems.append(system)
            asked.append(String(describing: messages))
            try await Task.sleep(for: .milliseconds(wait))
            await onEvent(.text("An answer."))
            await onEvent(.stopped(reason: "end_turn"))
        }
    }

    private func until(_ ok: () -> Bool) async {
        for _ in 0..<300 where !ok() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aQuestionIsAnsweredWithoutTheScreenAndSaved() async {
        let home = HomeModel(), client = Canned()
        home.makeClient = { client }
        #expect(home.vm.choosing)
        // "this" would mean the screen in a card; here there is none, and "1" isn't the menu's Summarize.
        home.vm.ask("what is this 1")
        await until { !home.vm.isWorking }
        #expect(home.vm.turns.last?.markdown == "An answer." && !home.vm.choosing)
        #expect(client.systems.first?.hasPrefix(Prompt.general) == true)
        let saved = CardHistory.shared.cards.first { $0.id == home.vm.savedID }
        #expect(saved?.title == "what is this 1" && saved?.app == "Ahamingo" && saved?.scope == "general")

        // A follow-up after coming back to it carries the conversation, and doesn't talk of a screen.
        home.newChat()
        #expect(home.vm.choosing && home.vm.savedID != saved?.id)
        if let saved { home.open(saved) }
        home.vm.ask("and why?")
        await until { !home.vm.isWorking }
        #expect(home.vm.turns.count == 2)
        #expect(client.asked.last?.contains("Earlier, on my screen") == false && client.asked.last?.contains("An answer.") == true)
        #expect(CardHistory.shared.cards.first { $0.id == home.vm.savedID }?.turns.count == 2)

        // Deleting the chat that's showing leaves a new one.
        CardHistory.shared.delete(home.vm.savedID)
        await until { home.vm.choosing }
        #expect(home.vm.choosing)
    }

    @Test func leavingMidAnswerStillSavesIt() async {
        let home = HomeModel(), client = Canned()
        client.wait = 200
        home.makeClient = { client }
        home.vm.ask("a slow question")
        let id = home.vm.savedID
        home.newChat()
        #expect(home.vm.choosing && home.vm.savedID != id)
        await until { CardHistory.shared.cards.contains { $0.id == id } }
        #expect(CardHistory.shared.cards.first { $0.id == id }?.turns.first?.markdown == "An answer.")
        CardHistory.shared.delete(id)
    }

    @Test func withoutAnAITheQuestionIsKept() {
        let home = HomeModel()
        home.makeClient = { nil }
        home.vm.ask("hello?")
        #expect(home.vm.draft == "hello?" && home.vm.choosing)
        home.newChat()
        #expect(home.vm.draft == "hello?")
    }

    @Test func keysInTheWindow() async {
        let home = HomeModel(), client = Canned()
        home.makeClient = { client }
        let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 200), styleMask: .titled, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        home.attach(w)
        func press(_ c: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], in number: Int? = nil) -> Bool {
            home.key(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: number ?? w.windowNumber,
                                      context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!)
        }
        #expect(!press("n", 45, .command, in: 0), "another window's keys aren't ours")
        #expect(!press("n", 45), "typing an n types an n")
        home.onScreen = true
        home.vm.ask("a question")
        await until { !home.vm.isWorking }
        let id = home.vm.savedID
        home.vm.debugSuggest(["What next?"])
        #expect(press("1", 18, .command) && home.vm.turns.last?.question == "What next?")
        await until { !home.vm.isWorking }
        #expect(press("n", 45, .command) && home.vm.choosing)
        // In the search box: arrows move, Esc goes back to the question.
        home.chats.searching = true
        home.chats.query = "zzz"
        #expect(press("", 53) && home.chats.query.isEmpty)
        CardHistory.shared.delete(id)
    }
}
}

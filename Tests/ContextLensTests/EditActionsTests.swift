import AppKit
import Testing
@testable import ContextLens

@MainActor @Suite struct EditActionsTests {
    private struct Canned: LLMClient {
        let model = "canned", reply: String
        func stream(system: String, messages: [[String: Any]], overrides: [String: Any],
                    onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
            await onEvent(.text(reply))
            await onEvent(.stopped(reason: "end_turn"))
        }
    }

    private func edited(_ text: String, _ reply: String, chip: Int) async -> EditViewModel {
        var t = EditTarget(); t.text = text; t.appName = "Notes"
        let vm = EditViewModel(target: t, client: Canned(reply: reply), presets: EditPreset.defaults)
        vm.pick(chip)
        for _ in 0..<200 where vm.phase == .working { try? await Task.sleep(for: .milliseconds(10)) }
        return vm
    }

    @Test func aNewUserStartsWithTwoActions() {
        #expect(EditPreset.defaults.map(\.id) == ["spelling", "tighten"])
        #expect(SmartAction.editOwn.title(SmartCues()) == EditPreset.ownName + "…")
    }

    @Test func fixesShowWhatChangedAndRewritesAreClean() async {
        let old = "I definately think that we shoud perhaps meet on thursday"
        #expect(await edited(old, "I definitely think that we should perhaps meet on Thursday", chip: 0).showChanges)
        let tight = await edited(old, "Let's meet Thursday", chip: 1)
        #expect(!tight.showChanges)
        #expect(tight.replacement == "Let's meet Thursday")
    }

    @Test func aWordAndItsReplacementDontRunTogether() {
        #expect(String(EditBar.marked(TextDiff("say teh word", "say the word")).characters) == "say teh the word")
        #expect(String(EditBar.marked(TextDiff("no change", "no change")).characters) == "no change")
    }
}

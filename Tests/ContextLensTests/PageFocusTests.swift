import Foundation
import Testing
@testable import ContextLens

/// What a preview opened from a card's link scrolls to. The page side runs in `ContextLens --focus-test`,
/// since this runner can't load pages.
@MainActor
struct PageFocusTests {
    @Test func sentenceAroundTheLinkedWords() {
        let text = "He won every year from 2014 to 2019. His snooker career has been more modest, with a highest ranking of 74. Next."
        let r = (text as NSString).range(of: "highest ranking of 74")
        #expect(PageFocus.sentence(in: text, around: r) == "His snooker career has been more modest, with a highest ranking of 74.")
    }

    @Test func focusUsesThePickedLinkAndWhatWasRead() {
        let vm = LensViewModel()
        let url = URL(string: "https://www.reddit.com/r/india/comments/x/")!
        vm.turns = [Turn(markdown: "A legend in billiards, with a [highest ranking of 74](\(url.absoluteString)). Also [29-time](https://en.wikipedia.org/wiki/Pankaj_Advani) champion.")]
        vm.quotes[url.absoluteString] = ["his highest ranking was 74"]
        // No link picked yet (a source chip): the first link to that page.
        let chip = vm.focus(for: url)
        #expect(chip?.label == "highest ranking of 74")
        #expect(chip?.sentence == "A legend in billiards, with a highest ranking of 74.")
        #expect(chip?.quotes == ["his highest ranking was 74"])
        // A link hovered just now wins.
        vm.pickedLink = (url, "74", "with a highest ranking of 74.", Date())
        #expect(vm.focus(for: url)?.label == "74")
        // A page nothing links to and nothing was read from: no focus.
        #expect(vm.focus(for: URL(string: "https://example.com/")!) == nil)
    }

    @Test func scriptCarriesTheWordsAsData() {
        let f = PageFocus(label: "a \"quoted\" </script> label", sentence: "x", quotes: ["y"])
        #expect(f.script.contains(#"a \"quoted\" <\/script> label"#) || f.script.contains(#"a \"quoted\" </script> label"#))
        #expect(f.script.hasPrefix("(function (spec)"))
    }
}

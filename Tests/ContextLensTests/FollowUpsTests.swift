import Testing
@testable import ContextLens

/// Suggested next questions are read out of whatever the model replies, and only real, new questions are kept.
@Suite struct FollowUpsTests {
    @Test func plainLines() {
        let r = "When does Rubin ship?\nHow much of Nvidia does Huang own?\nWho could succeed Huang?"
        #expect(FollowUps.parse(r) == ["When does Rubin ship?", "How much of Nvidia does Huang own?", "Who could succeed Huang?"])
    }

    @Test func listMarksNumbersAndQuotesComeOff() {
        let r = """
            Here are some follow-ups:
            1. "When does Rubin ship?"
            2) How much of Nvidia does Huang own?
            - **Who could succeed Huang?**
            • What did Nvidia's stock do after the keynote?
            """
        #expect(FollowUps.parse(r) == ["When does Rubin ship?", "How much of Nvidia does Huang own?", "Who could succeed Huang?"])
    }

    @Test func noneMeansNone() {
        #expect(FollowUps.parse("NONE").isEmpty)
        #expect(FollowUps.parse("none").isEmpty)
        #expect(FollowUps.parse("").isEmpty)
    }

    @Test func statementsRepeatsAndAskedOnesAreDropped() {
        let r = "Tell me more about Rubin.\nWhen does Rubin ship?\nwhen does rubin ship?\nWhat is Pasadena?\nWhy?"
        #expect(FollowUps.parse(r, asked: ["What is Pasadena?"]) == ["When does Rubin ship?"])
    }

    @Test func atMostThree() {
        let r = (1...6).map { "Question number \($0) here?" }.joined(separator: "\n")
        #expect(FollowUps.parse(r).count == 3)
    }

    @Test func numberedYearIsNotAListMark() {
        #expect(FollowUps.parse("2026 plans for Rubin, what are they?") == ["2026 plans for Rubin, what are they?"])
    }

    @Test func promptCarriesTheConversation() {
        let p = FollowUps.prompt(turns: [Turn(markdown: "# Jensen Huang\nCEO of [Nvidia](https://nvidia.com)."),
                                         Turn(question: "When did he start it?", markdown: "In 1993.")], page: "Nvidia news")
        #expect(p.contains("They are reading: Nvidia news"))
        #expect(p.contains("CEO of Nvidia."))          // links taken out
        #expect(p.contains("They asked: When did he start it?"))
        #expect(p.contains("NONE"))
    }
}

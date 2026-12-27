import Foundation
import Testing
@testable import ContextLens

/// The tests' own chats once ended up in the real list, 79 times. Never again.
@MainActor @Suite struct TestRunTests {
    @Test func testsWriteNowhereNearTheRealFiles() {
        #expect(TestRun.active)
        let real = TestRun.real.path
        for d in [CardHistory.shared.dir, Metrics.shared.directory, InteractionLog.shared.directory, TestRun.folder] {
            #expect(!d.path.hasPrefix(real), "\(d.path)")
        }
    }
}

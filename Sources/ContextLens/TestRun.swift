import Foundation

/// Test runs keep their chats, menu picks, usage stats and interaction log apart from the person's own, and never read theirs.
/// A run is a test when it's:
/// - the unit tests, or the bare `.build` binary (anything that isn't the installed app's bundle);
/// - a command-line check (`Ahamingo.app/Contents/MacOS/ContextLens --…`);
/// - a build with the test hooks (`HOOKS=1 ./build.sh`);
/// - the normal app opened with `open -a Ahamingo --args -testRun YES` (until it's opened normally again).
enum TestRun {
    static let isUnbundled = Bundle.main.bundleIdentifier != "com.jeet.ContextLens"
    static let isCommand = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
    static let isMarked: Bool = {
        #if ACCHA_HOOKS
        return true
        #else
        // Only the launch arguments count, so it can't be left on by mistake.
        let v = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["testRun"]
        return (v as? NSString)?.boolValue ?? (v as? Bool) ?? false
        #endif
    }()
    static let active = isUnbundled || isCommand || isMarked

    static let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Context Lens", isDirectory: true)
    /// Test chats made with the app stay here, to look at; the unit tests start empty each time.
    static let apart = isUnbundled
        ? FileManager.default.temporaryDirectory.appendingPathComponent("ahamingo-test-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        : real.appendingPathComponent("test runs", isDirectory: true)

    /// Where chats, menu picks and usage stats go.
    static var folder: URL { active ? apart : real }
    /// The interaction log. Command-line checks never write it, and `--log-cases` reads the real one.
    static var logFolder: URL { isUnbundled || isMarked ? apart : real }
}

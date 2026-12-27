import AppKit
import Foundation
import UserNotifications

// One-click setup of the free, private path: the open source AI engine (Ollama's own build, run from our data
// folder, unless an Ollama is already running), the model that fits this Mac, and the SearXNG search engine
// (through uv, which brings its own Python). Nothing here needs git, Python or Homebrew on the Mac.
// Until SearXNG is ready, local models search Wikipedia (SearchProvider's fallback).

@MainActor
final class FreeSetup: ObservableObject {
    static let shared = FreeSetup()

    enum State: Equatable {
        case waiting, working, done, failed(String)
    }

    /// One of the three things being set up.
    struct Part: Equatable {
        var state = State.waiting
        var progress: Double?      // 0…1 when known
        var detail = ""
    }

    @Published private(set) var engine = Part()
    @Published private(set) var model = Part()
    @Published private(set) var search = Part()
    @Published private(set) var plan: ModelChoice.Pick?
    private var task: Task<Void, Never>?

    /// The setup was asked for (and isn't finished): it carries on after a relaunch.
    private var started: Bool {
        get { UserDefaults.standard.bool(forKey: "freeSetupStarted") }
        set { UserDefaults.standard.set(newValue, forKey: "freeSetupStarted") }
    }

    var isRunning: Bool { task != nil }
    var isDone: Bool { engine.state == .done && model.state == .done }
    /// The whole thing, for the menu bar: model bytes count the most.
    var overall: Double? {
        guard isRunning else { return nil }
        let e = engine.state == .done ? 1 : engine.progress ?? 0
        let m = model.state == .done ? 1 : model.progress ?? 0
        return e * 0.05 + m * 0.95
    }

    /// Called whenever progress changes (the menu bar listens).
    var onChange: (() -> Void)?

    // MARK: Start

    /// The one click. Safe to call again: parts that are done are skipped.
    func start() {
        guard task == nil else { return }
        started = true
        task = Task { [weak self] in
            await self?.run()
            self?.task = nil
            self?.onChange?()
        }
    }

    /// At launch: start the engine we installed, and finish a setup that was interrupted.
    func resume() {
        if started { start(); return }
        if Engine.isOurs, AppSettings.shared.provider == .local {
            Task { try? await Engine.ensureRunning() }
        }
    }

    func stopEngine() { Engine.stop() }

    private func run() async {
        // The search engine doesn't depend on the AI, so it installs alongside.
        let searchJob = Task { await setUpSearch() }
        await setUpEngine()
        if engine.state == .done { await setUpModel() }
        await searchJob.value
        if isDone {
            started = false
            notifyReady()
        }
    }

    private func set(_ keyPath: ReferenceWritableKeyPath<FreeSetup, Part>, _ state: State, _ detail: String = "", progress: Double? = nil) {
        self[keyPath: keyPath] = Part(state: state, progress: progress, detail: detail)
        onChange?()
    }

    // MARK: Engine

    private func setUpEngine() async {
        if await Ollama.isUp() { return set(\.engine, .done, "Using the Ollama already on this Mac") }
        set(\.engine, .working, "Getting ready to run the model…", progress: 0)
        do {
            if !Engine.isInstalled {
                try await Engine.install { [weak self] p in self?.set(\.engine, .working, "Downloading Ollama, which runs the model…", progress: p) }
            }
            set(\.engine, .working, "Starting Ollama…", progress: 1)
            try await Engine.ensureRunning()
            set(\.engine, .done, "Ready")
        } catch {
            set(\.engine, .failed(error.localizedDescription), "Couldn't set up Ollama, which runs the model")
        }
    }

    // MARK: Model

    private func setUpModel() async {
        set(\.model, .working, "Choosing a model for this Mac…")
        let installed = (try? await Ollama.installed()) ?? []
        // A model the person chose themselves (Settings › Choose models) stays.
        let chosen = AppSettings.shared.localModel
        if !chosen.isEmpty, installed.contains(where: { $0 == chosen || $0 == chosen + ":latest" }) {
            use(chosen)
            return set(\.model, .done, "\(chosen) is ready")
        }
        // Someone who already has a fitting model keeps it.
        if let have = ModelChoice.tiers.map(\.name).first(where: { n in installed.contains { $0 == n || $0 == n + ":latest" } }) {
            use(have)
            return set(\.model, .done, "\(have) is ready")
        }
        let pick: ModelChoice.Pick
        switch await ModelChoice.pick() {
        case .fits(let p): pick = p
        case .noRoom(let p, let need, let free):
            // Not a smaller model behind the person's back: say what's needed (product manager).
            plan = p
            return set(\.model, .failed("\(p.name) needs \(ModelChoice.format(need)) free and this Mac has \(ModelChoice.format(free)). Clear some space and press Try again, or choose another model."),
                       "Not enough free space")
        }
        plan = pick
        set(\.model, .working, "Downloading \(pick.name)…", progress: 0)
        do {
            try await Ollama.pull(pick.name) { [weak self] p in
                self?.set(\.model, .working, "Downloading \(pick.name)… \(Int(p * 100))% of \(ModelChoice.format(pick.bytes))", progress: p)
            }
            use(pick.name)
            set(\.model, .done, "\(pick.name) is ready")
        } catch {
            set(\.model, .failed(error.localizedDescription), "Couldn't download \(pick.name)")
        }
    }

    private func use(_ name: String) {
        let d = UserDefaults.standard
        d.set(name, forKey: "localModel")
        d.set(AIProvider.local.rawValue, forKey: "provider")
        NotificationCenter.default.post(name: .shortcutChanged, object: nil)   // menus and hints read the model again
    }

    // MARK: Search

    private func setUpSearch() async {
        if SearXNG.isInstalled { return set(\.search, .done, "Ready") }
        set(\.search, .working, "Setting up web search…", progress: 0)
        do {
            try await SearchInstall.run { [weak self] step, of, what in
                self?.set(\.search, .working, what, progress: Double(step) / Double(of))
            }
            set(\.search, .done, "Ready")
        } catch {
            // Lookups still search Wikipedia; Settings › Intelligence can try again.
            set(\.search, .failed(error.localizedDescription), "Web search uses Wikipedia for now")
        }
    }

    // MARK: Done

    private func notifyReady() {
        guard TourWindow.shared.window?.isKeyWindow != true else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent()
            c.title = "Ahamingo is ready"
            c.body = "Point at anything and press \(AppSettings.shared.shortcut.label)."
            center.add(UNNotificationRequest(identifier: "freeSetupReady", content: c, trigger: nil))
        }
    }
}

// MARK: - Which model

enum ModelChoice {
    struct Pick: Equatable { var name: String; var bytes: Int64 }

    /// Best first. `memory` is the least RAM it runs well with; `bytes` a fallback size when the registry can't be read.
    /// Change the recommendation here (benchmark results: Benchmark/results).
    static let tiers: [(name: String, memory: UInt64, bytes: Int64)] = [
        ("gemma4:26b", 32 << 30, 18_000_000_000),
        ("gemma4:e4b", 16 << 30, 6_600_000_000),
        ("gemma4:e2b", 0, 7_200_000_000),
    ]

    enum Fit { case fits(Pick), noRoom(Pick, need: Int64, free: Int64) }

    /// The recommended model for this Mac's memory, with its real download size, and whether the disk has room
    /// (the download plus 3 GB to spare). It never steps down to a smaller model by itself.
    static func pick(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) async -> Fit {
        let t = tiers.first { memory >= $0.memory } ?? tiers[tiers.count - 1]
        let p = Pick(name: t.name, bytes: await registrySize(t.name) ?? t.bytes)
        let need = p.bytes + 3_000_000_000
        if let free = freeDisk(), free < need { return .noRoom(p, need: need, free: free) }
        return .fits(p)
    }

    /// What `pick` would choose, without asking the registry (for the first screen).
    static var likely: (name: String, bytes: Int64) {
        let m = ProcessInfo.processInfo.physicalMemory
        let t = tiers.first { m >= $0.memory } ?? tiers[tiers.count - 1]
        return (t.name, t.bytes)
    }

    static func freeDisk() -> Int64? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    /// The model's layers added up, from Ollama's registry.
    static func registrySize(_ name: String) async -> Int64? {
        let parts = name.split(separator: ":")
        guard parts.count == 2, let u = URL(string: "https://registry.ollama.ai/v2/library/\(parts[0])/manifests/\(parts[1])") else { return nil }
        var r = URLRequest(url: u, timeoutInterval: 6)
        r.setValue("application/vnd.docker.distribution.manifest.v2+json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let layers = o["layers"] as? [[String: Any]] else { return nil }
        let sum = layers.compactMap { ($0["size"] as? NSNumber)?.int64Value }.reduce(0, +)
        return sum > 0 ? sum : nil
    }

    static func format(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000
        return gb >= 10 ? "\(Int(gb.rounded())) GB" : String(format: "%.1f GB", gb)
    }
}

// MARK: - The engine

extension Ollama {
    static func isUp() async -> Bool {
        guard let r = try? request("api/version", timeout: 1.5),
              let (_, resp) = try? await URLSession.shared.data(for: r) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}

/// Ollama's own macOS build, downloaded from its GitHub releases and checked to be signed by Ollama.
@MainActor
enum Engine {
    /// `--setup-test` puts everything in its own folder instead.
    static var home = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Context Lens/engine")
    static var binary: URL { home.appendingPathComponent("ollama") }
    /// Ollama's Apple team. A download signed by anyone else is thrown away.
    static let team = "3MU9H2V9Y9"
    private static var server: Process?

    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: binary.path) }
    /// We run the engine (rather than an Ollama the person installed).
    static var isOurs: Bool { isInstalled }

    static func install(progress: @escaping @MainActor (Double) -> Void) async throws {
        let asset = try await GitHubRelease.asset(repo: "ollama/ollama", named: "ollama-darwin.tgz")
        let file = try await Downloader.fetch(asset, progress: progress)
        defer { try? FileManager.default.removeItem(at: file) }
        let staging = home.deletingLastPathComponent().appendingPathComponent("engine-new")
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try await Shell.run("/usr/bin/tar", ["-xzf", file.path, "-C", staging.path])
        let exe = staging.appendingPathComponent("ollama")
        guard FileManager.default.isExecutableFile(atPath: exe.path) else { throw SetupError("The download had no engine in it.") }
        try await verify(exe)
        try? FileManager.default.removeItem(at: home)
        try FileManager.default.moveItem(at: staging, to: home)
    }

    /// Signed with Ollama's Developer ID, and intact.
    static func verify(_ exe: URL) async throws {
        try await Shell.run("/usr/bin/codesign", ["--verify", "--strict", exe.path])
        let info = try await Shell.run("/usr/bin/codesign", ["-dv", "--verbose=2", exe.path], stderr: true)
        guard info.contains("TeamIdentifier=\(team)"), info.contains("Authority=Developer ID Application") else {
            throw SetupError("The Ollama download isn't signed by Ollama, so it wasn't used.")
        }
    }

    /// Starts our engine on Ollama's usual address unless something already answers there.
    static func ensureRunning() async throws {
        if await Ollama.isUp() { return }
        guard isInstalled else { throw SetupError("Ollama isn't installed.") }
        if server?.isRunning != true {
            let p = Process()
            p.executableURL = binary
            p.arguments = ["serve"]
            var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ANTHROPIC") }
            env["OLLAMA_HOST"] = Ollama.base.host.map { "\($0):\(Ollama.base.port ?? 11434)" } ?? "127.0.0.1:11434"
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            server = p
        }
        for _ in 0..<50 {
            if await Ollama.isUp() { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
        throw SetupError("Ollama didn't start.")
    }

    static func stop() {
        server?.terminate()
        server = nil
    }
}

// MARK: - The search engine

/// SearXNG without git or Python on the Mac: uv (one signed-off binary from Astral's GitHub releases) brings
/// Python 3.12 and the packages, all kept in Application Support/Context Lens/searxng.
enum SearchInstall {
    static var home = SearXNG.home

    static func run(progress: @escaping @MainActor (Int, Int, String) -> Void) async throws {
        let home = self.home
        let fm = FileManager.default
        try fm.createDirectory(at: home, withIntermediateDirectories: true)

        await progress(0, 4, "Getting the search engine's installer…")
        let arch = machineIsARM ? "aarch64" : "x86_64"
        let uvAsset = try await GitHubRelease.asset(repo: "astral-sh/uv", named: "uv-\(arch)-apple-darwin.tar.gz")
        let uvFile = try await Downloader.fetch(uvAsset) { _ in }
        defer { try? fm.removeItem(at: uvFile) }
        let tools = home.appendingPathComponent("tools")
        try? fm.removeItem(at: tools)
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)
        try await Shell.run("/usr/bin/tar", ["-xzf", uvFile.path, "-C", tools.path, "--strip-components", "1"])
        let uv = tools.appendingPathComponent("uv")
        guard fm.isExecutableFile(atPath: uv.path) else { throw SetupError("The search installer download had no uv in it.") }

        await progress(1, 4, "Downloading the search engine…")
        let src = home.appendingPathComponent("src")
        if !fm.fileExists(atPath: src.appendingPathComponent("requirements.txt").path) {
            let tar = try await Downloader.fetch(URL(string: "https://github.com/searxng/searxng/archive/refs/heads/master.tar.gz")!) { _ in }
            defer { try? fm.removeItem(at: tar) }
            try? fm.removeItem(at: src)
            try fm.createDirectory(at: src, withIntermediateDirectories: true)
            try await Shell.run("/usr/bin/tar", ["-xzf", tar.path, "-C", src.path, "--strip-components", "1"])
        }

        // uv keeps its Python and cache in our folder, not the person's home.
        let env = ["UV_PYTHON_INSTALL_DIR": home.appendingPathComponent("python").path,
                   "UV_CACHE_DIR": home.appendingPathComponent("uv-cache").path,
                   "UV_NO_CONFIG": "1"]
        await progress(2, 4, "Getting Python for the search engine…")
        if !fm.isExecutableFile(atPath: home.appendingPathComponent("venv/bin/python").path) {
            try await Shell.run(uv.path, ["venv", "-q", "--python", "3.12", home.appendingPathComponent("venv").path], env: env)
        }
        await progress(3, 4, "Installing the search engine…")
        try await Shell.run(uv.path, ["pip", "install", "-q", "--python", home.appendingPathComponent("venv/bin/python").path,
                                      "-r", src.appendingPathComponent("requirements.txt").path], env: env)
        try writeSettings(home.appendingPathComponent("settings.yml"))
        try? fm.removeItem(at: home.appendingPathComponent("uv-cache"))
    }

    /// The same settings as Scripts/setup-searxng.sh: this Mac only, port 8917, JSON on.
    static func writeSettings(_ url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw SetupError("Couldn't make a secret key.") }
        let secret = bytes.map { String(format: "%02x", $0) }.joined()
        let yml = """
        use_default_settings: true
        general:
          instance_name: "Ahamingo search"
        search:
          formats: [html, json]
        server:
          bind_address: "127.0.0.1"
          port: 8917
          secret_key: "\(secret)"
          limiter: false

        """
        FileManager.default.createFile(atPath: url.path, contents: Data(yml.utf8), attributes: [.posixPermissions: 0o600])
    }

    static var machineIsARM: Bool {
        var sys = utsname()
        uname(&sys)
        return withUnsafeBytes(of: &sys.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }.hasPrefix("arm64")
    }
}

// MARK: - Helpers

struct SetupError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

enum GitHubRelease {
    /// The download address of a file in a repository's latest release.
    static func asset(repo: String, named: String) async throws -> URL {
        var r = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!, timeoutInterval: 15)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let assets = o["assets"] as? [[String: Any]],
              let s = assets.first(where: { $0["name"] as? String == named })?["browser_download_url"] as? String,
              let u = URL(string: s), u.host == "github.com" else {
            throw SetupError("Couldn't find \(named) on GitHub. Check the internet connection and try again.")
        }
        return u
    }
}

/// Downloads to a temporary file, reporting 0…1.
enum Downloader {
    static func fetch(_ url: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let watcher = Watcher(progress)
        let (tmp, resp) = try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 60), delegate: watcher)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: tmp)
            throw SetupError("A download failed (\((resp as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: tmp, to: keep)
        return keep
    }

    private final class Watcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let report: @MainActor (Double) -> Void
        private var last = -1.0
        init(_ r: @escaping @MainActor (Double) -> Void) { report = r }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
            guard t > 0 else { return }
            let p = Double(w) / Double(t)
            guard p - last >= 0.01 || p >= 1 else { return }
            last = p
            Task { @MainActor in report(p) }
        }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}

enum Shell {
    /// Runs a program off the main thread; throws with its last output line when it fails.
    @discardableResult
    static func run(_ path: String, _ args: [String], env: [String: String] = [:], stderr: Bool = false) async throws -> String {
        try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ANTHROPIC") }.merging(env) { $1 }
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            guard p.terminationStatus == 0 else {
                let last = text.split(separator: "\n").last.map(String.init) ?? "exit \(p.terminationStatus)"
                throw SetupError("\(URL(fileURLWithPath: path).lastPathComponent) failed: \(last)")
            }
            return text
        }.value
    }
}

/// `ContextLens --setup-test <folder> [-ollamaURL http://127.0.0.1:<port>]`: installs the engine and the search engine
/// into that folder (not the app's), starts the engine on the given address, checks it answers, and stops it.
/// Downloads no model and touches no settings.
@MainActor
enum SetupTest {
    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--setup-test"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        Engine.home = dir.appendingPathComponent("engine")
        SearchInstall.home = dir.appendingPathComponent("searxng")
        Task { @MainActor in
            let t0 = Date()
            func say(_ s: String) { print(String(format: "%6.1fs  ", Date().timeIntervalSince(t0)) + s) }
            say("memory \(ProcessInfo.processInfo.physicalMemory >> 30) GB, free disk \(ModelChoice.freeDisk().map(ModelChoice.format) ?? "?")")
            switch await ModelChoice.pick() {
            case .fits(let p): say("would download \(p.name) (\(ModelChoice.format(p.bytes)))")
            case .noRoom(let p, let need, let free): say("\(p.name): not enough room, needs \(ModelChoice.format(need)), free \(ModelChoice.format(free))")
            }
            for t in ModelChoice.tiers { say("  \(t.name): \(await ModelChoice.registrySize(t.name).map(ModelChoice.format) ?? "registry unreadable")") }
            do {
                if !Engine.isInstalled {
                    try await Engine.install { p in if Int(p * 100) % 25 == 0 { say("engine \(Int(p * 100))%") } }
                }
                say("engine installed and signed by Ollama")
                if await Ollama.isUp() { say("something already answers at \(Ollama.base); not starting ours") }
                else { try await Engine.ensureRunning(); say("engine answers at \(Ollama.base)"); Engine.stop() }
            } catch { say("engine FAILED: \(error.localizedDescription)") }
            do {
                try await SearchInstall.run { n, of, what in say("search \(n)/\(of): \(what)") }
                say("search engine installed")
            } catch { say("search FAILED: \(error.localizedDescription)") }
            exit(0)
        }
        NSApplication.shared.run()
    }
}

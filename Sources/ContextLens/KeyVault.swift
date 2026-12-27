import Foundation

/// Where Ahamingo keeps its keys: the Claude key and search keys.
///
/// In the Keychain, through the small AcchaKeys service inside the app (Keys/main.swift says why it's a separate program).
/// Keys that older builds kept in files are moved over the first time they're read, and the file is deleted only once the
/// Keychain has given the same key back. Builds without the service (signed without a certificate, or the bare binary that
/// tests and scripts run) use the files, readable only by the user.
final class KeyVault: @unchecked Sendable {
    enum Item: String, CaseIterable {
        case claude = "anthropic-api-key", search = "search-keys"
        fileprivate var file: String { self == .claude ? rawValue : rawValue + ".json" }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Where keys go. `get` gives nil when there's no such key and throws when it can't tell.
    protocol Store {
        func get(_ name: String) throws -> Data?
        func set(_ name: String, _ value: Data?) throws
    }

    static let shared = KeyVault(store: ServiceStore(), folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Context Lens", isDirectory: true))

    private let store: Store?, folder: URL
    private let lock = NSLock()
    private var known: [Item: Data?] = [:]

    init(store: Store?, folder: URL) {
        self.store = store
        self.folder = folder
    }

    var usesKeychain: Bool { store != nil }

    /// Reads all keys once, off the main thread, so the first lookup doesn't wait for it.
    func warmUp() { DispatchQueue.global(qos: .userInitiated).async { Item.allCases.forEach { _ = self.read($0) } } }

    func read(_ item: Item) -> Data? {
        lock.withLock {
            if let k = known[item] { return k }
            let file = folder.appendingPathComponent(item.file)
            let old = (try? Data(contentsOf: file)).flatMap { $0.isEmpty ? nil : $0 }
            guard let store else { return old }
            do {
                var value = try store.get(item.rawValue)
                if let old {
                    // Saving to the Keychain removes the file, so one that's there was written later, by an older build.
                    if value != old {
                        try store.set(item.rawValue, old)
                        value = try store.get(item.rawValue)
                    }
                    // The file goes only when its key is safely in the Keychain.
                    if value == old {
                        try FileManager.default.removeItem(at: file)
                        lensLog.notice("keys: moved \(item.rawValue, privacy: .public) to the Keychain")
                    }
                }
                known[item] = .some(value)
                return value
            } catch {
                // Not remembered, so the next read tries again.
                lensLog.error("keys: couldn't read \(item.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return old
            }
        }
    }

    func write(_ item: Item, _ value: Data?) throws {
        try lock.withLock {
            let file = folder.appendingPathComponent(item.file), fm = FileManager.default
            if let store {
                try store.set(item.rawValue, value)
                known[item] = .some(value)
                try? fm.removeItem(at: file)
                return
            }
            guard let value else { try? fm.removeItem(at: file); return }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Made private before anything is in it, then swapped in whole.
            let temp = file.appendingPathExtension("new")
            try? fm.removeItem(at: temp)
            guard fm.createFile(atPath: temp.path, contents: value, attributes: [.posixPermissions: 0o600]), rename(temp.path, file.path) == 0 else {
                throw Failure(errorDescription: "The file couldn't be written.")
            }
        }
    }
}

/// `ContextLens --key-check [write|delete]`: whether this build can use the Keychain, without showing any key. `write` and
/// `delete` use a made-up search key, and only when there's no real one.
enum KeyCheck {
    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--key-check") else { return }
        guard let store = ServiceStore() else { print("no key service in this build"); exit(1) }
        let sample = Data(#"{"test":"made-up"}"#.utf8), name = KeyVault.Item.search.rawValue
        do {
            let now = try store.get(name)
            switch args.dropFirst(i + 1).first {
            case "write" where now == nil: try store.set(name, sample)
            case "delete" where now == sample: try store.set(name, nil)
            default: break
            }
            for item in KeyVault.Item.allCases {
                let v = try store.get(item.rawValue)
                print("\(item.rawValue): \(v == nil ? "none" : v == sample ? "the made-up one" : "there")")
            }
        } catch { print("refused: \(error.localizedDescription)"); exit(1) }
        exit(0)
    }
}

/// Must match the protocol in Keys/main.swift.
@objc(AcchaKeyService) protocol AcchaKeyService {
    func get(_ name: String, reply: @escaping (Data?, Int32) -> Void)
    func set(_ name: String, value: Data?, reply: @escaping (Int32) -> Void)
}

/// The AcchaKeys service in this app's bundle; nil when the build has none.
private final class ServiceStore: KeyVault.Store {
    static let name = "com.jeet.AcchaKeys"

    init?() {
        guard FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appendingPathComponent("Contents/XPCServices/AcchaKeys.xpc").path) else { return nil }
    }

    private func ask(_ call: (AcchaKeyService) -> Void) throws {
        let c = NSXPCConnection(serviceName: Self.name)
        c.remoteObjectInterface = NSXPCInterface(with: AcchaKeyService.self)
        c.resume()
        defer { c.invalidate() }
        var lost: Error?
        let proxy = c.synchronousRemoteObjectProxyWithErrorHandler { lost = $0 }
        guard let service = proxy as? AcchaKeyService else { throw KeyVault.Failure(errorDescription: "The key service isn't answering.") }
        call(service)
        if let lost { throw lost }
    }

    func get(_ name: String) throws -> Data? {
        var found: Data?, status: Int32 = 0
        try ask { $0.get(name) { found = $0; status = $1 } }
        if status == errSecItemNotFound { return nil }
        try check(status)
        return found
    }

    func set(_ name: String, _ value: Data?) throws {
        var status: Int32 = 0
        try ask { $0.set(name, value: value) { status = $0 } }
        try check(status)
    }

    private func check(_ status: Int32) throws {
        guard status != errSecSuccess else { return }
        throw KeyVault.Failure(errorDescription: "The Keychain said no: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")")
    }
}

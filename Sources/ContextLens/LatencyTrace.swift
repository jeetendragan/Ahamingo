import Foundation

/// Timings of each step of a local lookup, for speed work. Off unless the environment names a file in LAT_TRACE;
/// one JSON line per lookup with the steps in order (no prompt or answer text).
enum LatencyTrace {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var t0 = Date()
    nonisolated(unsafe) private static var steps: [[String: Any]] = []
    nonisolated(unsafe) private static var callFirst: Double?
    private static let file = ProcessInfo.processInfo.environment["LAT_TRACE"]
    /// A different "time" for each lookup, the same for every request it makes.
    nonisolated(unsafe) static var second = 0
    static let nonce = ProcessInfo.processInfo.environment["LAT_TODAY_NONCE"] != nil
    private static func ms() -> Int { Int(Date().timeIntervalSince(t0) * 1000) }

    static func begin() { guard file != nil else { return }; lock.withLock { t0 = Date(); steps = []; callFirst = nil } }
    static func mark(_ name: String) { guard file != nil else { return }; lock.withLock { steps.append(["step": name, "at": ms()]) } }
    static func firstToken() {
        guard file != nil else { return }
        lock.withLock { if callFirst == nil { callFirst = Double(ms()) } }
    }
    /// Ollama's own numbers for one request, when it finishes.
    static func call(_ o: [String: Any], maxTokens: Int) {
        guard file != nil else { return }
        func d(_ k: String) -> Int { Int((o[k] as? Double ?? 0) / 1e6) }
        lock.withLock {
            steps.append(["step": "call", "max": maxTokens, "at": ms(), "first": callFirst ?? -1, "load": d("load_duration"),
                          "promptTok": o["prompt_eval_count"] ?? 0, "promptMs": d("prompt_eval_duration"),
                          "outTok": o["eval_count"] ?? 0, "genMs": d("eval_duration")])
            callFirst = nil
        }
    }
    static func end() {
        guard let file else { return }
        lock.withLock {
            let line = (try? JSONSerialization.data(withJSONObject: ["total": ms(), "steps": steps])) ?? Data()
            if let h = FileHandle(forWritingAtPath: file) ?? { FileManager.default.createFile(atPath: file, contents: nil); return FileHandle(forWritingAtPath: file) }() {
                h.seekToEndOfFile(); h.write(line + Data("\n".utf8)); try? h.close()
            }
        }
    }
}

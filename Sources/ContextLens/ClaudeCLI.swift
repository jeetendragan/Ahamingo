import Foundation

/// Answers through the `claude` command line tool instead of the API, so benchmark reference answers run on the
/// user's own Claude subscription and not on the API key. Only for `--eval` (model names "cli:<model>", e.g. cli:sonnet):
/// the app itself always uses the API.
/// The app's system prompt replaces Claude Code's own, and the only tool allowed is web search.
struct ClaudeCLIClient: LLMClient {
    /// The pages listed in a WebSearch tool result: {"title":…,"url":…} pairs.
    static func pages(in text: String) -> [(String, String)] {
        let re = try! NSRegularExpression(pattern: #"\{"title":"((?:[^"\\]|\\.)*)","url":"((?:[^"\\]|\\.)*)"\}"#)
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 2)), ns.substring(with: $0.range(at: 1)))
        }
    }

    /// What `claude --model` takes: an alias (haiku, sonnet, opus) or a full model id.
    let model: String

    static var executable: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func stream(system: String, messages: [[String: Any]], overrides: [String: Any],
                onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
        guard let exe = Self.executable else { throw ClaudeError(message: "The claude command line tool isn't installed.") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["-p", "--model", model, "--system-prompt", system, "--tools", "WebSearch", "--allowedTools", "WebSearch",
                       "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                       "--no-session-persistence", "--strict-mcp-config", "--setting-sources", "project"]
        // Never the API key: the point is to use the subscription.
        p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ANTHROPIC") }
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        let input = Pipe(), output = Pipe(), errors = Pipe()
        (p.standardInput, p.standardOutput, p.standardError) = (input, output, errors)
        try p.run()
        for m in messages {
            let line = try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": m["role"] ?? "user", "content": m["content"] ?? ""]])
            input.fileHandleForWriting.write(line + Data("\n".utf8))
        }
        try input.fileHandleForWriting.close()

        var usage = Usage(), failure: String?
        for try await line in output.fileHandleForReading.bytes.lines {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            switch o["type"] as? String {
            case "assistant":
                // Each assistant message is one turn. Text before a search is preamble, as with the API.
                let blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                for b in blocks {
                    if b["type"] as? String == "tool_use" { usage.webSearches += 1; await onEvent(.searching) }
                    if let t = b["text"] as? String, !t.isEmpty { await onEvent(.text(t)) }
                }
            case "user":
                // Web search results come back as tool results: their pages are what the answer's links may point at.
                let blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                for b in blocks where b["type"] as? String == "tool_result" {
                    let content = b["content"]
                    let text = (content as? String)
                        ?? (content as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
                    for (url, title) in Self.pages(in: text) { await onEvent(.searchResult(url: url, title: title)) }
                }
            case "result":
                if o["is_error"] as? Bool == true { failure = o["result"] as? String ?? "error" }
                if let u = o["usage"] as? [String: Any] {
                    usage.input = (u["input_tokens"] as? Int ?? 0) + (u["cache_read_input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
                    usage.output = u["output_tokens"] as? Int ?? 0
                }
                await onEvent(.usage(usage))
                await onEvent(.stopped(reason: o["stop_reason"] as? String ?? "end_turn"))
            default: break
            }
        }
        p.waitUntilExit()
        if let failure { throw ClaudeError(message: "claude: \(failure)") }
        if p.terminationStatus != 0 {
            let err = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw ClaudeError(message: "claude exited \(p.terminationStatus): \(err.prefix(300))")
        }
    }
}

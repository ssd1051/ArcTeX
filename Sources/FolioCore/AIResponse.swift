import Foundation

/// Decode whole JSONL records so a partial UTF-8 sequence never corrupts a suggestion.
struct AIResponse {
    let provider: AIProvider
    let onUpdate: @Sendable (String) -> Void
    private var pending = Data()
    private var received = 0
    private var proposal = ""
    private var lastUpdate = ""
    private var complete = false
    private(set) var issue: AIWriterError?

    init(provider: AIProvider, onUpdate: @escaping @Sendable (String) -> Void) {
        self.provider = provider
        self.onUpdate = onUpdate
    }

    mutating func accept(_ chunk: Data) throws {
        received += chunk.count
        guard received <= 8 * 1_024 * 1_024 else { throw AIWriterError.tooLarge }
        pending.append(chunk)
        while let newline = pending.firstIndex(of: 10) {
            let line = pending[..<newline]
            pending.removeSubrange(...newline)
            try decode(line)
        }
    }

    mutating func endRecords() throws {
        if !pending.isEmpty {
            let line = pending
            pending = Data()
            try decode(line)
        }
    }

    mutating func finish(removeFences: Bool = true) throws -> String {
        try endRecords()
        guard complete else { throw issue ?? AIWriterError.invalidResponse }
        guard !proposal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !proposal.contains("\0") else { throw AIWriterError.invalidResponse }
        guard proposal.utf8.count <= 1_048_576 else { throw AIWriterError.tooLarge }
        let result = removeFences ? Self.unfenced(proposal) : proposal
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIWriterError.invalidResponse
        }
        if result != lastUpdate { onUpdate(result) }
        return result
    }

    private mutating func decode(_ line: Data) throws {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = event["type"] as? String else {
            issue = AIWriterError.classify(line) ?? issue
            return
        }
        if type == "error" || type == "turn.failed" || event["error"] != nil || event["is_error"] as? Bool == true ||
            (type == "result" && event["status"] as? String == "error") {
            issue = AIWriterError.classify(line) ?? issue ?? .failed(provider)
        }
        // Stop if a CLI version or machine policy unexpectedly enables tool execution.
        if indicatesToolUse(type, event: event) { throw AIWriterError.failed(provider) }
        switch provider {
        case .codex:
            if type == "turn.failed" { throw issue ?? AIWriterError.failed(provider) }
            if type == "turn.completed" { complete = true }
            if type == "item.completed", let item = event["item"] as? [String: Any],
               item["type"] as? String == "agent_message", item["phase"] as? String != "commentary" {
                proposal = item["text"] as? String ?? ""
            }
        case .claude:
            if type == "result" {
                guard event["is_error"] as? Bool != true else { throw issue ?? AIWriterError.failed(provider) }
                complete = true
                proposal = event["result"] as? String ?? ""
            } else if type == "stream_event", let payload = event["event"] as? [String: Any],
                      let delta = payload["delta"] as? [String: Any], delta["type"] as? String == "text_delta" {
                try append(delta["text"] as? String)
            }
        case .gemini:
            if type == "result" {
                guard event["status"] as? String == "success" else { throw issue ?? AIWriterError.failed(provider) }
                complete = true
            } else if type == "message", event["role"] as? String == "assistant" {
                try append(event["content"] as? String)
            }
        }
    }

    private func indicatesToolUse(_ type: String, event: [String: Any]) -> Bool {
        switch provider {
        case .gemini:
            return type == "tool_use" || type == "tool_result"
        case .codex:
            guard let item = event["item"] as? [String: Any],
                  let kind = item["type"] as? String else { return false }
            return ["command_execution", "file_change", "mcp_tool_call", "web_search",
                    "collab_tool_call", "image_generation", "image_view", "computer_call"].contains(kind)
        case .claude:
            let payload = event["event"] as? [String: Any]
            let block = payload?["content_block"] as? [String: Any]
            let message = event["message"] as? [String: Any]
            let content = message?["content"] as? [[String: Any]] ?? []
            return block?["type"] as? String == "tool_use" || content.contains { $0["type"] as? String == "tool_use" }
        }
    }

    private mutating func append(_ delta: String?) throws {
        guard let delta, !delta.isEmpty else { return }
        proposal.append(delta)
        guard proposal.utf8.count <= 1_048_576 else { throw AIWriterError.tooLarge }
        lastUpdate = proposal
        onUpdate(proposal)
    }

    private static func unfenced(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```"), trimmed.hasSuffix("\n```"),
              let first = trimmed.firstIndex(of: "\n") else { return text }
        return String(trimmed[trimmed.index(after: first)...].dropLast(4))
    }
}

extension AIWriterError {
    /// A classifier returns a fixed category only. Never pass the CLI's diagnostic
    /// strings, which can contain credentials or manuscript text, to the UI.
    static func classify(_ data: Data) -> AIWriterError? {
        guard !data.isEmpty else { return nil }
        let text = String(decoding: data.suffix(65_536), as: UTF8.self).lowercased()
            .replacingOccurrences(of: "_", with: " ")
        func mentions(_ tokens: String...) -> Bool { tokens.contains { text.contains($0) } }
        func status(_ codes: String) -> Bool {
            text.range(of: #"(?<![0-9])(?:\#(codes))(?![0-9])"#, options: .regularExpression) != nil
        }
        if mentions("env: node:", "node: command not found", "node: not found", "spawn node enoent",
                    "node.js version", "requires node", "unsupported engine") { return .missingNode }
        if mentions("unknown feature", "unknown argument", "unexpected argument", "unrecognized option",
                    "invalid option", "unknown option", "unknown flag", "unrecognized arguments",
                    "unknown command", "unsupported option", "unrecognized subcommand") { return .version }
        if status("429") || mentions("quota", "rate limit", "rate-limit", "usage limit", "too many requests",
                    "resource exhausted", "out of credits", "credit balance", "billing hard limit") { return .quota }
        if mentions("model not found", "model does not exist", "unknown model", "model is not supported",
                    "not a valid model", "invalid model", "unsupported model", "model not supported",
                    "model is not available") { return .unknownModel }
        if mentions("not logged in", "not authenticated", "no codex credentials", "missing api key", "not signed in",
                    "please log in", "please sign in", "please run /login", "codex login", "requires authentication",
                    "missing authentication", "no authentication", "no api key", "auth required",
                    "no auth", "please set an auth method", "login required") { return .notLoggedIn }
        if status("401|403") || mentions("invalid api key", "invalid x-api-key", "unauthorized", "forbidden", "permission denied",
                    "incorrect api key", "authentication failed", "authentication error", "unauthenticated",
                    "invalid token", "access denied", "token expired") { return .authorization }
        if mentions("network", "fetch failed", "connection refused", "connection reset", "connect error",
                    "timed out", "timeout", "enotfound", "etimedout", "econn", "dns error", "certificate",
                    "error sending request", "unable to connect", "could not resolve", "stream disconnected",
                    "proxy error", "failed to connect", "tls handshake") { return .network }
        return nil
    }
}

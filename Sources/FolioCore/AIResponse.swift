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

    mutating func finish() throws -> String {
        if !pending.isEmpty { try decode(pending) }
        guard complete, !proposal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !proposal.contains("\0") else { throw AIWriterError.invalidResponse }
        let result = Self.unfenced(proposal)
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIWriterError.invalidResponse
        }
        if result != lastUpdate { onUpdate(result) }
        return result
    }

    private mutating func decode(_ line: Data) throws {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = event["type"] as? String else { return }
        // Stop if a CLI version or machine policy unexpectedly enables tool execution.
        if indicatesToolUse(type, event: event) { throw AIWriterError.failed(provider) }
        switch provider {
        case .codex:
            if type == "turn.failed" { throw AIWriterError.failed(provider) }
            if type == "turn.completed" { complete = true }
            if type == "item.completed", let item = event["item"] as? [String: Any],
               item["type"] as? String == "agent_message", item["phase"] as? String != "commentary" {
                proposal = item["text"] as? String ?? ""
            }
        case .claude:
            if type == "result" {
                guard event["is_error"] as? Bool != true else { throw AIWriterError.failed(provider) }
                complete = true
                proposal = event["result"] as? String ?? ""
            } else if type == "stream_event", let payload = event["event"] as? [String: Any],
                      let delta = payload["delta"] as? [String: Any], delta["type"] as? String == "text_delta" {
                try append(delta["text"] as? String)
            }
        case .gemini:
            if type == "result" {
                guard event["status"] as? String == "success" else { throw AIWriterError.failed(provider) }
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
            return ["command_execution", "file_change", "mcp_tool_call", "web_search"].contains(kind)
        case .claude:
            let payload = event["event"] as? [String: Any]
            let block = payload?["content_block"] as? [String: Any]
            return block?["type"] as? String == "tool_use"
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

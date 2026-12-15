import Foundation

private final class AIUpdates: @unchecked Sendable {
    private let lock = NSLock()
    private var values = [String]()

    var snapshots: [String] { lock.withLock { values } }
    func record(_ text: String) { lock.withLock { values.append(text) } }
}

private func fixture(_ directory: URL, _ body: String) throws -> URL {
    let script = directory.appendingPathComponent("test CLI \(UUID().uuidString)")
    let content = """
    #!/bin/sh
    set -eu
    test -z "$(ls -A)"
    printf '%s' "$PWD" > "$0.cwd"
    \(body)
    """
    try content.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    return script
}

private func testAIProviders(_ directory: URL) async throws {
    let inputCheck = #"""
    case "$*" in *SECRET_PROMPT*|*SECRET_SELECTION*) exit 9;; esac
    content="$(cat)"
    case "$content" in *SECRET_PROMPT*) ;; *) exit 8;; esac
    case "$content" in *SECRET_SELECTION*) ;; *) exit 7;; esac
    """#
    let scripts: [(AIProvider, String)] = [
        (.codex, #"""
        case "$*" in *--sandbox\ read-only*--disable\ shell_tool*--json*) ;; *) exit 4;; esac
        printf '%s\n' '{"type":"thread.started"}' '{"type":"item.completed","item":{"type":"reasoning","text":"private"}}'
        printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"```latex\n本地测试\n```"}}'
        printf '%s\n' '{"type":"turn.completed"}'
        """#),
        (.claude, #"""
        case "$*" in *--tools\ \ *--strict-mcp-config*--include-partial-messages*) ;; *) exit 4;; esac
        printf '%s\n' '{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"本地"}}}'
        printf '%s\n' '{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"测试"}}}'
        printf '%s\n' '{"type":"assistant","message":{"content":[{"text":"本地测试"}]}}'
        printf '%s\n' '{"type":"result","is_error":false,"result":"本地测试"}'
        """#),
        (.gemini, #"""
        while [ "$1" != --admin-policy ]; do shift; done
        grep -Fq 'decision = "deny"' "$2"
        grep -Fq 'toolName = "*"' "$2"
        printf '%s\n' '{"type":"message","role":"user","content":"hidden input"}'
        printf '%s\n' '{"type":"message","role":"assistant","content":"本地","delta":true}'
        printf '%s\n' '{"type":"message","role":"assistant","content":"测试","delta":true}'
        printf '%s' '{"type":"result","status":"success"}'
        """#)
    ]
    for (provider, body) in scripts {
        let url = try fixture(directory, inputCheck + "\n" + body)
        let updates = AIUpdates()
        let result = try await AIWriter.run(
            provider: provider, executable: url, instruction: "SECRET_PROMPT",
            selection: "SECRET_SELECTION", onUpdate: { updates.record($0) }
        )
        try check(result == "本地测试", "\(provider.title) returned wrong content")
        let expected = provider == .codex ? ["本地测试"] : ["本地", "本地测试"]
        try check(updates.snapshots == expected, "\(provider.title) cumulative updates")
        let workingPath = try String(contentsOf: url.appendingPathExtension("cwd"), encoding: .utf8)
        try check(!FileManager.default.fileExists(atPath: workingPath), "Remove AI scratch after completion")
        try check(!provider.setup.isEmpty && provider.id == provider.rawValue, "CLI setup and identity")
    }
}

private func expectAIError(_ expected: AIWriterError, _ operation: () async throws -> String) async throws {
    do {
        _ = try await operation()
        try check(false, "AI should reject this result")
    } catch let error as AIWriterError {
        try check(error == expected, "Unexpected error \(error)")
        try check(!error.localizedDescription.contains("private"), "Never echo CLI errors or prompts")
    }
}

private func testAIProcessFailures(_ directory: URL) async throws {
    let cases: [(String, AIWriterError)] = [
        ("printf 'private' >&2; exit 8", .failed(.claude)),
        ("cat >/dev/null; echo private", .invalidResponse),
        (#"cat >/dev/null; echo '{"type":"result","is_error":true,"result":"private"}'"#, .failed(.claude)),
        (#"cat >/dev/null; echo '{"type":"result","result":"   "}'"#, .invalidResponse),
        (#"cat >/dev/null; echo '{"type":"stream_event","event":{"delta":{"type":"text_delta","text":"partial"}}}'"#, .invalidResponse)
    ]
    for (body, expected) in cases {
        let script = try fixture(directory, body)
        try await expectAIError(expected) {
            try await AIWriter.run(provider: .claude, executable: script,
                                   instruction: "new paragraph", selection: "", onUpdate: { _ in })
        }
    }
    try await expectAIError(.invalidInput) {
        try await AIWriter.propose(provider: .codex, instruction: "  ", selection: "", onUpdate: { _ in })
    }
    try await expectAIError(.invalidInput) {
        try await AIWriter.propose(provider: .gemini, instruction: "x", selection: "\0", onUpdate: { _ in })
    }
    try await expectAIError(.missing(.codex)) {
        try await AIWriter.run(provider: .codex, executable: nil, instruction: "x", selection: "", onUpdate: { _ in })
    }
}

private func testAICancellation(_ directory: URL) async throws {
    let slow = try fixture(directory, "exec /bin/sleep 20")
    let start = ContinuousClock.now
    try await expectAIError(.timeout) {
        try await AIWriter.run(provider: .codex, executable: slow, instruction: "x", selection: "",
                               timeout: .milliseconds(120), onUpdate: { _ in })
    }
    let task = Task {
        try await AIWriter.run(provider: .gemini, executable: slow, instruction: "x", selection: "",
                               onUpdate: { _ in })
    }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    do {
        _ = try await task.value
        try check(false, "Cancellation must abort active CLI")
    } catch is CancellationError {}
    try check(start.duration(to: .now) < .seconds(4), "Timeout and cancellation return promptly")
}

private func testAIStreamingSafety(_ directory: URL) async throws {
    let script = try fixture(directory, #"""
    content="$(cat)"
    case "$content" in *"Generate a new LaTeX fragment"*) ;; *) exit 9;; esac
    case "$content" in *@*) exit 8;; esac
    printf '%s\n' '{"type":"result","is_error":false,"result":"A new paragraph."}'
    """#)
    let text = try await AIWriter.run(provider: .claude, executable: script,
                                      instruction: "write about @local", selection: "", onUpdate: { _ in })
    try check(text == "A new paragraph.", "Generate at cursor without exposing file references")
    let body = #"""
    {"type":"message","role":"assistant","content":"中文。","delta":true}
    {"type":"result","status":"success"}
    """#
    var response = AIResponse(provider: .gemini, onUpdate: { _ in })
    for byte in body.utf8 { try response.accept(Data([byte])) }
    try check(try response.finish() == "中文。", "Decode split UTF-8 in a streamed message")
    try await expectAIError(.tooLarge) {
        var response = AIResponse(provider: .codex, onUpdate: { _ in })
        try response.accept(Data(repeating: 65, count: 8_388_609))
        return try response.finish()
    }
    let events = #"""
    {"type":"tool_use","tool_name":"run_shell_command"}
    {"type":"message","role":"assistant","content":"private"}
    {"type":"result","status":"success"}
    """#
    try await expectAIError(.failed(.gemini)) {
        var response = AIResponse(provider: .gemini, onUpdate: { _ in })
        try response.accept(Data(events.utf8))
        return try response.finish()
    }
}

func runAITests() async throws {
    let directory = Portable.temp.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await testAIProviders(directory)
    try await checkCLIHome(directory)
    try await testAIInvocations(directory)
    try await testAIProbes(directory)
    try await testAIDiagnostics(directory)
    try await testAIProcessFailures(directory)
    try await testAICancellation(directory)
    try await testAIStreamingSafety(directory)
}

#if AI_TEST_STANDALONE
@main
private struct AIRunner {
    static func main() async throws { try await runAITests() }
}
#endif

private func testAIInvocations(_ directory: URL) async throws {
    let key = UUID().uuidString
    let checks = #"""
    case "$*" in *"\#(key)"*|*"RAW_DIAGNOSTIC"*|*"SECRET_PROMPT"*) exit 13 ;; esac
    case "$*" in *"--model custom.test-1"*) ;; *) exit 14 ;; esac
    # API keys use a fresh CLI home for this request only.
    test "$HOME" = "$(dirname "$PWD")/key-session"
    test "$CFFIXED_USER_HOME" = "$HOME"
    test -d "$HOME"
    case "$PWD" in "$TMPDIR"*) ;; *) exit 17 ;; esac
    test "$(cat)" = "RAW_DIAGNOSTIC"
    """#
    let cases: [(AIProvider, String, String)] = [
        (.codex, "CODEX_API_KEY", #"{"type":"item.completed","item":{"type":"agent_message","text":"ready"}}\n{"type":"turn.completed"}"#),
        (.claude, "ANTHROPIC_API_KEY", #"{"type":"result","result":"ready"}"#),
        (.gemini, "GEMINI_API_KEY", #"{"type":"message","role":"assistant","content":"ready"}\n{"type":"result","status":"success"}"#)
    ]
    for (provider, variable, json) in cases {
        let script = try fixture(directory, checks + "\ntest \"$\(variable)\" = \"\(key)\"\nprintf '\(json)\\n'")
        let invocation = AIInvocation(provider: provider, executable: script, model: "custom.test-1", apiKey: key)
        let result = try await AIWriter.diagnose(using: invocation, prompt: "RAW_DIAGNOSTIC")
        try check(result == "ready", "诊断使用指定模型、独立密钥及原始 stdin")
    }
    let edit = try fixture(directory, #"""
    case "$(cat)" in *"SECRET_PROMPT"*) ;; *) exit 8 ;; esac
    printf '%s\n' '{"type":"result","result":"Edited."}'
    """#)
    let connection = AIInvocation(provider:.claude, executable:edit)
    let value = try await AIWriter.propose(using:connection, instruction:"SECRET_PROMPT", selection:"a", onUpdate:{ _ in })
    try check(value == "Edited.", "自定义 CLI 编辑接口")
    try await expectAIError(.invalidModel) {
        try await AIWriter.diagnose(using: AIInvocation(provider:.claude, executable:edit, model:"--tools"), prompt:"x")
    }
    try await expectAIError(.invalidKey) {
        try await AIWriter.diagnose(using: AIInvocation(provider:.claude, executable:edit, apiKey:"private\nkey"), prompt:"x")
    }
    try await expectAIError(.invalidPrompt) {
        try await AIWriter.diagnose(using:connection, prompt:"  ")
    }
    try await expectAIError(.missing(.codex)) {
        try await AIWriter.diagnose(using:AIInvocation(provider:.codex, executable:directory), prompt:"x")
    }
}

private func testAIProbes(_ directory: URL) async throws {
    let ping = try fixture(directory, #"""
    case "$(cat)" in *ARCTEX_OK*) ;; *) exit 19 ;; esac
    printf '%s\n' '{"type":"result","result":"ARCTEX_OK"}'
    """#)
    try await AIWriter.test(AIInvocation(provider:.claude, executable:ping))
    let noise = try fixture(directory, #"""
    cat >/dev/null
    printf '%s\n' '{"type":"result","result":"Not quite ARCTEX_OK"}'
    """#)
    try await expectAIError(.unexpectedProbe) {
        try await AIWriter.test(AIInvocation(provider:.claude, executable:noise))
        return ""
    }
}

private func testAIDiagnostics(_ directory: URL) async throws {
    let failures: [(String, AIWriterError)] = [
        ("env: node: No such file or directory", .missingNode),
        ("error: unexpected argument --ignore-user-config", .version),
        ("Unknown feature: shell_tool", .version),
        ("invalid_api_key", .authorization),
        ("Not logged in. Please run /login", .notLoggedIn),
        ("network unreachable: Connection refused", .network),
        ("insufficient_quota", .quota),
        ("model_not_found", .unknownModel)
    ]
    for (reason, failure) in failures {
        let script = try fixture(directory, "cat >/dev/null\nprintf '%s' 'private \(reason)' >&2\nexit 7")
        try await expectAIError(failure) {
            try await AIWriter.diagnose(using:AIInvocation(provider:.codex, executable:script), prompt:"private")
        }
    }
    let event = try fixture(directory, #"""
    cat >/dev/null
    printf '%s' '{"type":"turn.failed","error":{"message":"private rate limit exceeded"}}'
    exit 1
    """#)
    try await expectAIError(.quota) {
        try await AIWriter.diagnose(using:AIInvocation(provider:.codex, executable:event), prompt:"private")
    }
    let verbose = try fixture(directory, #"""
    cat >/dev/null
    /usr/bin/head -c 131072 /dev/zero >&2
    printf '%s\n' '{"type":"result","result":"valid"}'
    """#)
    let text = try await AIWriter.diagnose(using:AIInvocation(provider:.claude, executable:verbose), prompt:"x")
    try check(text == "valid", "持续排空 stderr，避免子进程拥塞")
}

private func checkCLIHome(_ folder: URL) async throws {
    for provider in AIProvider.allCases {
        let cli = try fixture(folder, #"""
        cat >/dev/null
        printf '%s' "$HOME" > "$0.home"
        test "$HOME" = "$CFFIXED_USER_HOME"
        test -z "${CODEX_API_KEY:-}${OPENAI_API_KEY:-}${ANTHROPIC_API_KEY:-}${GEMINI_API_KEY:-}"
        case "$1" in
          exec)
            test "$CODEX_HOME" = "$HOME/.codex"
            printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"ready"}}' '{"type":"turn.completed"}'
            ;;
          -p)
            test "$CLAUDE_CONFIG_DIR" = "$HOME/.claude"
            printf '%s\n' '{"type":"result","result":"ready"}'
            ;;
          -e)
            test "$GEMINI_CLI_HOME" = "$HOME"
            printf '%s\n' '{"type":"message","role":"assistant","content":"ready"}' '{"type":"result","status":"success"}'
            ;;
        esac
        """#)
        let connection = AIInvocation(provider: provider, executable: cli)
        _ = try await AIWriter.diagnose(using: connection, prompt: "test")
        let home = try String(contentsOf: cli.appendingPathExtension("home"), encoding: .utf8)
        let expected = provider == .codex ? CodexLogin.appHome : Portable.home
        try check(home == expected.path, "Only the independent Codex sign-in uses the app home")
    }
}

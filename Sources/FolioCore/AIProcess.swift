import Foundation
import Darwin

/// Provide explicit storage locations for each child process. Callers select
/// the regular CLI profile, an app-owned profile, or a temporary home.
enum ExternalProcessHome {
    static func environment(home: URL = Portable.home) -> [String: String] {
        [
            "HOME": home.path, "CFFIXED_USER_HOME": home.path,
            "TMPDIR": Portable.temp.path + "/", "TMP": Portable.temp.path, "TEMP": Portable.temp.path,
            "XDG_CACHE_HOME": home.appendingPathComponent("Library/Caches").path,
            "XDG_CONFIG_HOME": home.appendingPathComponent(".config").path,
            "XDG_STATE_HOME": home.appendingPathComponent(".local/state").path,
            "XDG_DATA_HOME": home.appendingPathComponent(".local/share").path
        ]
    }
}

extension AIProvider {
    var apiKeyNames: [String] {
        switch self {
        case .codex: return ["CODEX_API_KEY", "OPENAI_API_KEY"]
        case .claude: return ["ANTHROPIC_API_KEY"]
        case .gemini: return ["GEMINI_API_KEY"]
        }
    }

    var credentialNames: [String] {
        switch self {
        case .codex: return apiKeyNames
        case .claude: return apiKeyNames + ["CLAUDE_CODE_OAUTH_TOKEN"]
        case .gemini: return apiKeyNames + ["GOOGLE_API_KEY"]
        }
    }

    static var loginEnvironment: [String: String] {
        #if CHECK
        return [:] // A test CLI must never receive the developer's sign-in.
        #else
        let allowed = Set(allCases.flatMap(\.credentialNames) + ["GOOGLE_CLOUD_PROJECT"])
        return ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) && !$0.value.isEmpty }
        #endif
    }

    func hasCredential(in environment: [String: String]) -> Bool {
        credentialNames.contains { environment[$0]?.isEmpty == false }
    }
}

/// A single request. Parent pipe endpoints never block the cooperative thread pool.
final class AIProcess {
    private let provider: AIProvider
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()

    init(provider: AIProvider, executable: URL, arguments: [String], directory: URL,
         apiKey: String? = nil, localCodex: LocalCodex? = nil) throws {
        try Portable.requireLocal(directory)
        self.provider = provider
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let scratch = directory.deletingLastPathComponent()
        if let localCodex {
            guard provider == .codex, apiKey == nil else { throw AIWriterError.authorization }
            process.environment = Self.baseEnvironment
            try localCodex.configure(process, scratch: scratch, offline: false)
        } else {
            process.environment = try Self.environment(for: provider, apiKey: apiKey, scratch: scratch)
        }
        let writer = input.fileHandleForWriting.fileDescriptor
        try Self.nonBlocking(writer)
        try Self.nonBlocking(output.fileHandleForReading.fileDescriptor)
        try Self.nonBlocking(errors.fileHandleForReading.fileDescriptor)
        guard fcntl(writer, F_SETNOSIGPIPE, 1) != -1 else { throw AIWriterError.failed(provider) }
    }

    private static var baseEnvironment: [String: String] {
        let allowed = ["USER", "LOGNAME", "SHELL", "LANG", "HTTP_PROXY", "HTTPS_PROXY",
                       "NO_PROXY", "http_proxy", "https_proxy", "no_proxy"]
        return ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
    }

    private static func credentials(for provider: AIProvider, apiKey: String?) -> [String: String] {
        if let apiKey { return Dictionary(uniqueKeysWithValues: provider.apiKeyNames.map { ($0, apiKey) }) }
        let allowed = provider.credentialNames + (provider == .gemini ? ["GOOGLE_CLOUD_PROJECT"] : [])
        return AIProvider.loginEnvironment.filter { allowed.contains($0.key) }
    }

    private static func environment(for provider: AIProvider, apiKey: String?, scratch: URL) throws -> [String: String] {
        // A session key must not be combined with an existing account or persist in its settings.
        let home: URL
        if apiKey != nil || (provider == .codex && CodexLogin.hasEnvironmentKey) {
            home = scratch.appendingPathComponent("key-session", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } else {
            home = provider == .codex ? CodexLogin.appHome : Portable.home
        }
        let settings: [String: String]
        switch provider {
        case .codex:
            settings = ["CODEX_HOME": try CodexLogin.prepareHome(home).path]
        case .claude:
            let directory = home.appendingPathComponent(".claude", isDirectory: true)
            try Portable.requireLocal(directory)
            settings = ["CLAUDE_CONFIG_DIR": directory.path]
        case .gemini:
            try Portable.requireLocal(home.appendingPathComponent(".gemini", isDirectory: true))
            settings = ["GEMINI_CLI_HOME": home.path]
        }
        return baseEnvironment.merging(ExternalProcessHome.environment(home: home)) { _, new in new }
            .merging(settings) { _, new in new }
            .merging(credentials(for: provider, apiKey: apiKey)) { _, new in new }
            .merging(["PATH": AIProvider.searchPaths.joined(separator: ":"), "NO_COLOR": "1"]) { _, new in new }
    }

    private static func nonBlocking(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL)
        guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { throw AIWriterError.invalidResponse }
    }

    func execute(_ data: Data, timeout: Duration, removeFences: Bool = true,
                 onUpdate: @escaping @Sendable (String) -> Void) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var response = AIResponse(provider: provider, onUpdate: onUpdate)
        var diagnostics = Data()
        try Task.checkCancellation()
        try process.run()
        defer {
            if process.isRunning { stop() }
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            try? errors.fileHandleForReading.close()
        }
        do {
            try await communicate(data, deadline: deadline, response: &response, diagnostics: &diagnostics)
            try Task.checkCancellation()
            try response.endRecords()
            guard process.terminationStatus == 0 else { throw response.issue ?? AIWriterError.failed(provider) }
            return try response.finish(removeFences: removeFences)
        } catch let failure as AIWriterError {
            if failure == .invalidResponse || failure == .failed(provider) || failure == .timeout {
                throw AIWriterError.classify(diagnostics) ?? response.issue ?? failure
            }
            throw failure
        }
    }

    // Drain both pipes even when one is noisy. Retain only a bounded tail of
    // stderr in memory, long enough to recognize a fixed error category.
    private func communicate(_ data: Data, deadline: ContinuousClock.Instant, response: inout AIResponse,
                             diagnostics: inout Data) async throws {
        var offset = 0
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw AIWriterError.timeout }
            let running = process.isRunning
            if running && offset < data.count { offset = try send(data, from: offset) }
            let errorCount = try read(errors, buffer: &buffer)
            if errorCount > 0 {
                diagnostics.append(contentsOf: buffer.prefix(errorCount))
                if diagnostics.count > 65_536 { diagnostics.removeFirst(diagnostics.count - 65_536) }
            }
            let count = try read(output, buffer: &buffer)
            if count > 0 { try response.accept(Data(buffer.prefix(count))) }
            if count > 0 || errorCount > 0 { continue }
            if !running { return }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func read(_ pipe: Pipe, buffer: inout [UInt8]) throws -> Int {
        let count = Darwin.read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
        if count >= 0 { return count }
        if errno == EAGAIN || errno == EINTR { return 0 }
        throw AIWriterError.failed(provider)
    }

    private func send(_ bytes: Data, from offset: Int) throws -> Int {
        let writer = input.fileHandleForWriting
        let count = bytes.withUnsafeBytes { raw -> Int in
            guard let start = raw.baseAddress else { return 0 }
            return Darwin.write(writer.fileDescriptor, start.advanced(by: offset), raw.count - offset)
        }
        if count == -1 && (errno == EAGAIN || errno == EINTR) { return offset }
        if count == -1 && errno == EPIPE {
            try? writer.close()
            return bytes.count // Parse the rejected command's diagnostic before reporting failure.
        }
        guard count > 0 else { throw AIWriterError.failed(provider) }
        let next = offset + count
        if next == bytes.count { try writer.close() }
        return next
    }

    private func stop() {
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        // Include the native subprocess of a Node CLI wrapper only in its own process group.
        let target = getpgid(pid) == pid ? -pid : pid
        kill(target, SIGKILL)
    }
}

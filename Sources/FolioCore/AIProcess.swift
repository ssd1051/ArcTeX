import Foundation
import Darwin

/// CLI tools use the current user's sign-in. Git sync supplies its own temporary home.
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

/// A single request. Parent pipe endpoints never block the cooperative thread pool.
final class AIProcess {
    private let provider: AIProvider
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(provider: AIProvider, executable: URL, arguments: [String], directory: URL) throws {
        try Portable.requireLocal(directory)
        self.provider = provider
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = try Self.environment(for: provider)
        let writer = input.fileHandleForWriting.fileDescriptor
        try Self.nonBlocking(writer)
        try Self.nonBlocking(output.fileHandleForReading.fileDescriptor)
        guard fcntl(writer, F_SETNOSIGPIPE, 1) != -1 else { throw AIWriterError.failed(provider) }
    }

    private static func environment(for provider: AIProvider) throws -> [String: String] {
        let allowed = ["USER", "LOGNAME", "SHELL", "LANG", "HTTP_PROXY", "HTTPS_PROXY",
                       "NO_PROXY", "http_proxy", "https_proxy", "no_proxy"]
        let service: [String]
        let directory: URL
        let setting: [String: String]
        switch provider {
        case .codex:
            service = ["OPENAI_API_KEY", "CODEX_API_KEY"]
            directory = Portable.home.appendingPathComponent(".codex")
            setting = ["CODEX_HOME": directory.path]
        case .claude:
            service = ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN"]
            directory = Portable.home.appendingPathComponent(".claude")
            setting = ["CLAUDE_CONFIG_DIR": directory.path]
        case .gemini:
            service = ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_CLOUD_PROJECT"]
            directory = Portable.home.appendingPathComponent(".gemini")
            setting = ["GEMINI_CLI_HOME": Portable.home.path]
        }
        try Portable.requireLocal(directory)
        let inherited = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) || service.contains($0.key) }
        return inherited.merging(ExternalProcessHome.environment()) { _, new in new }
            .merging(setting) { _, new in new }
            .merging(["PATH": AIProvider.searchPaths.joined(separator: ":"), "NO_COLOR": "1"]) { _, new in new }
    }

    private static func nonBlocking(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL)
        guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { throw AIWriterError.invalidResponse }
    }

    func execute(_ data: Data, timeout: Duration,
                 onUpdate: @escaping @Sendable (String) -> Void) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var response = AIResponse(provider: provider, onUpdate: onUpdate)
        var offset = 0
        var buffer = [UInt8](repeating: 0, count: 32_768)
        try Task.checkCancellation()
        try process.run()
        defer {
            if process.isRunning { stop() }
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw AIWriterError.timeout }
            let running = process.isRunning
            if running && offset < data.count { offset = try send(data, from: offset) }
            let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            if count > 0 {
                try response.accept(Data(buffer.prefix(count)))
                continue
            }
            if count == -1 && errno != EAGAIN && errno != EINTR { throw AIWriterError.failed(provider) }
            if !running && count <= 0 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard process.terminationStatus == 0 else { throw AIWriterError.failed(provider) }
        return try response.finish()
    }

    private func send(_ bytes: Data, from offset: Int) throws -> Int {
        let writer = input.fileHandleForWriting
        let count = bytes.withUnsafeBytes { raw -> Int in
            guard let start = raw.baseAddress else { return 0 }
            return Darwin.write(writer.fileDescriptor, start.advanced(by: offset), raw.count - offset)
        }
        if count == -1 && (errno == EAGAIN || errno == EINTR) { return offset }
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

import Darwin
import Foundation

/// Login is started only by a direct user action. The CLI owns the browser
/// callback and credential file. ArcTeX only receives an exit status.
enum CodexLogin {
    enum Failure: LocalizedError {
        case missingCLI, storage, timeout, checkFailed, loginFailed, notConfirmed

        var errorDescription: String? {
            switch self {
            case .missingCLI:
                return L("Could not start Codex CLI. Check the installation and executable permissions.",
                         "无法启动 Codex CLI，请检查安装和执行权限。")
            case .storage:
                return L("Cannot use the Codex sign-in folder. Check its permissions and symbolic links.",
                         "Codex 登录目录不可用。请检查目录权限和符号链接。")
            case .timeout:
                return L("Codex timed out. Check the network, finish signing in, and try again.",
                         "Codex 等待超时。请检查网络，并在浏览器完成授权后重新检查登录。")
            case .checkFailed:
                return L("Could not verify the Codex sign-in. Check the CLI version and access permissions.",
                         "无法检查 Codex 登录状态，请检查访问权限和命令行版本。")
            case .loginFailed:
                return L("Codex sign-in failed. Check your connection, default browser, and CLI version.",
                         "Codex 登录未完成。请检查网络、默认浏览器和命令行版本后重试。")
            case .notConfirmed:
                return L("Codex sign-in is unconfirmed. Finish authorizing in your browser and check again.",
                         "尚未确认 Codex 登录状态。请完成浏览器授权后再检查。")
            }
        }
    }

    static let appHome = Portable.support.appendingPathComponent("Codex", isDirectory: true)
    static var hasEnvironmentKey: Bool {
        AIProvider.codex.hasCredential(in: AIProvider.loginEnvironment)
    }

    static func isLoggedIn(executable: URL) async throws -> Bool {
        try await check(executable: executable, timeout: .seconds(12))
    }

    static func localStatus(_ session: LocalCodex) async throws -> Bool {
        switch try await run(executable: session.executable, status: true, timeout: .seconds(12), local: session) {
        case 0: return true
        case 1: return false
        default: throw Failure.checkFailed
        }
    }

    static func login(executable: URL) async throws {
        let result = try await run(executable: executable, status: false, timeout: .seconds(300))
        guard result == 0 else { throw Failure.loginFailed }
        guard try await isLoggedIn(executable: executable) else { throw Failure.notConfirmed }
    }

    static func check(executable: URL, timeout: Duration) async throws -> Bool {
        switch try await run(executable: executable, status: true, timeout: timeout) {
        case 0: return true
        case 1: return false
        default: throw Failure.checkFailed
        }
    }

    // Sign-in and API-key requests use private homes inside ArcTeX storage.
    // Never create, change permissions on, or read the user's regular Codex files.
    static func prepareHome(_ home: URL = appHome) throws -> URL {
        let directory = home.appendingPathComponent(".codex", isDirectory: true)
        guard home.isFileURL, home.pathComponents.count > Portable.support.pathComponents.count,
              home.pathComponents.starts(with: Portable.support.pathComponents) else { throw Failure.storage }
        try ensurePrivateDirectory(home)
        try ensurePrivateDirectory(directory)
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Failure.storage }
        defer { close(fd) }
        var info = stat()
        for name in ["auth.json", "config.toml"] {
            if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                      info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw Failure.storage }
            } else if errno != ENOENT { throw Failure.storage }
        }
        return directory
    }

    private static func ensurePrivateDirectory(_ directory: URL) throws {
        do { try Portable.requireLocal(directory) }
        catch { throw Failure.storage }
        guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw Failure.storage }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Failure.storage }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0 else { throw Failure.storage }
    }

    private static func run(executable: URL, status: Bool, timeout: Duration, local: LocalCodex? = nil) async throws -> Int32 {
        try Task.checkCancellation()
        guard AIInvocation.isExecutable(executable) else { throw Failure.missingCLI }
        let directory = try local == nil ? prepareHome() : appHome
        let work = Portable.temp.appendingPathComponent("CodexLogin-\(UUID())", isDirectory: true)
        do {
            try Portable.requireLocal(work)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
        } catch { throw Failure.storage }
        defer { try? FileManager.default.removeItem(at: work) }

        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = work
        process.arguments = ["login", "-c", #"cli_auth_credentials_store="file""#] + (status ? ["status"] : [])
        process.environment = environment(directory: directory)
        try local?.configure(process,scratch: work, offline: true)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        do { try process.run() } catch { throw Failure.missingCLI }
        defer { if process.isRunning { stop(process) } }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while process.isRunning {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard process.terminationReason == .exit else {
            throw status ? Failure.checkFailed : Failure.loginFailed
        }
        return process.terminationStatus
    }

    private static func environment(directory: URL) -> [String: String] {
        let allowed = ["USER", "LANG", "LOGNAME", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY",
                       "http_proxy", "https_proxy", "no_proxy"]
        let settings = ["CODEX_HOME": directory.path, "PATH": AIProvider.searchPaths.joined(separator: ":"),
                        "NO_COLOR": "1"]
        return ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
            .merging(ExternalProcessHome.environment(home: appHome)) { _, external in external }
            .merging(settings) { _, fixed in fixed }
    }

    private static func stop(_ process: Process) {
        let pid = process.processIdentifier
        guard pid > 0, process.isRunning else { return }
        // Include a Node wrapper only when this child is the leader of its own group.
        let target = getpgid(pid) == pid ? -pid : pid
        Darwin.kill(target, SIGKILL)
    }
}

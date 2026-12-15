import Foundation
import Darwin

/// The official CLI owns authentication. A private, request-scoped CODEX_HOME
/// has one read-only reference to the existing sign-in, never a copy of it.
struct LocalCodex: Sendable {
    let executable: URL
    private let auth: URL
    private static let sandbox = URL(fileURLWithPath: "/usr/bin/sandbox-exec")

    static let bundledExecutables: [URL] = {
        let apps = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
        let paths = ["ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                     "Codex.app/Contents/Resources/codex"]
        return apps.flatMap { folder in paths.map { folder.appendingPathComponent($0) } }
    }()

    static func trusted(_ url: URL) -> Bool {
        guard url.isFileURL, [nil, "", "localhost"].contains(url.host),
              !url.path.utf8.contains(0), url.standardizedFileURL.path == url.path else { return false }
        let actual = url.resolvingSymlinksInPath().path
        if bundledExecutables.contains(where: { $0.path == url.path }) { return actual == url.path }
        return ["/opt/homebrew", "/usr/local"].contains { base in
            guard url.path == base + "/bin/codex" else { return false }
            return actual == base + "/lib/node_modules/@openai/codex/bin/codex.js" ||
                actual.hasPrefix(base + "/Caskroom/codex/") || actual.hasPrefix(base + "/Cellar/codex/")
        }
    }

    static func detect(_ cli: URL) -> Self? {
        #if CHECK
        return nil // Unit tests only use their own synthetic fixture.
        #else
        guard trusted(cli) else { return nil }
        return try? make(cli, auth: Portable.home.appendingPathComponent(".codex/auth.json"))
        #endif
    }

    #if CHECK
    static func fixture(_ cli: URL, auth: URL) throws -> Self { try make(cli, auth: auth) }
    #endif

    private static func make(_ cli: URL, auth: URL) throws -> Self {
        var info = stat()
        guard FileManager.default.isExecutableFile(atPath: sandbox.path),
              auth.resolvingSymlinksInPath().path == auth.path, lstat(auth.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0 else { throw CodexLogin.Failure.storage }
        return Self(executable: cli, auth: auth)
    }

    // Launch status checks offline. Both checks and model requests deny writes
    // outside the scratch directory, including updates to the shared sign-in.
    func configure(_ child: Process, scratch: URL, offline: Bool) throws {
        try Portable.requireLocal(scratch)
        guard child.executableURL == executable else { throw CodexLogin.Failure.missingCLI }
        #if !CHECK
        guard Self.trusted(executable) else { throw CodexLogin.Failure.missingCLI }
        #endif
        _ = try Self.make(executable, auth: auth)
        let account = scratch.appendingPathComponent("codex-session", isDirectory: true)
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: account.appendingPathComponent("auth.json"), withDestinationURL: auth)
        let settings = ["CODEX_HOME": account.path, "CODEX_SQLITE_HOME": account.path,
                        "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                        "TMPDIR": scratch.path + "/", "TEMP": scratch.path, "TMP": scratch.path]
        child.environment = (child.environment ?? [:])
            .merging(ExternalProcessHome.environment(home: scratch)) { _, new in new }
            .merging(settings) { _, value in value }
        let profile = """
        (version 1)
        (allow default)
        (deny file-read-data (subpath (param "ACCOUNT")))
        (allow file-read-data (literal (param "LOGIN")))
        (deny file-write*)
        (allow file-write* (subpath (param "WORK")) (literal "/dev/null"))
        """ + (offline ? "\n(deny network*)" : "")
        let args = ["-D", "WORK=" + scratch.path, "-D", "ACCOUNT=" + auth.deletingLastPathComponent().path,
                    "-D", "LOGIN=" + auth.path, "-p", profile, executable.path] + (child.arguments ?? [])
        child.executableURL = Self.sandbox
        child.arguments = args
    }
}

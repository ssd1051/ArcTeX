import Darwin
import Foundation

func runCodexLoginTests() async throws {
    let folder = Portable.temp.appendingPathComponent("Login fixtures \(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let client = try loginFixture(folder, #"""
    test "$HOME/.codex" = "$CODEX_HOME"
    test "$HOME" = "$CFFIXED_USER_HOME"
    test "$HOME/Library/Caches" = "$XDG_CACHE_HOME"
    test -d "$CODEX_HOME"
    for key in OPENAI_API_KEY CODEX_API_KEY CODEX_ACCESS_TOKEN; do
        if /usr/bin/printenv "$key" >/dev/null; then exit 23; fi
    done
    test -z "$(cat)"
    printf '%s' "$HOME" > "$0.home"
    case "$PWD" in "$TMPDIR"*) ;; *) exit 22;; esac
    printf '%s' "$PWD" > "$0.cwd"
    test "$1" = login
    test "$2" = -c
    test "$3" = 'cli_auth_credentials_store="file"'
    if [ "$#" = 4 ] && [ "$4" = status ]; then
        if [ -f "$0.signed-in" ]; then exit 0; else exit 1; fi
    fi
    test "$#" = 3
    : > "$0.signed-in"
    """#)
    try check(try await CodexLogin.isLoggedIn(executable: client) == false, "未登录时只检查状态")
    try await CodexLogin.login(executable: client)
    try check(try await CodexLogin.isLoggedIn(executable: client), "独立 Codex 登录后状态可见")
    let expected = Portable.support.appendingPathComponent("Codex", isDirectory: true)
    let used = try String(contentsOf: client.appendingPathExtension("home"), encoding: .utf8)
    try check(used == expected.path && used != Portable.home.path, "Login must not touch the user's shared Codex home")
    try check(!CodexLogin.hasEnvironmentKey, "Ignore real API keys during tests")
    try expectFailure { _ = try CodexLogin.prepareHome(Portable.home) }
    let cwd = try String(contentsOf: client.appendingPathExtension("cwd"), encoding: .utf8)
    try check(!FileManager.default.fileExists(atPath: cwd), "检查完成后清理临时目录")
    try await loginErrorTests(folder)
    try await loginCancellationTests(folder)
}

private func loginFixture(_ folder: URL, _ body: String) throws -> URL {
    let path = folder.appendingPathComponent("Fake Codex \(UUID())")
    try Data(("#!/bin/sh\nset -eu\n" + body + "\n").utf8).write(to: path, options: .withoutOverwriting)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    return path
}

private func loginErrorTests(_ folder: URL) async throws {
    let bad = try loginFixture(folder, "echo PRIVATE_CLI_OUTPUT >&2; echo PRIVATE_CLI_OUTPUT; exit 9")
    for status in [true, false] {
        do {
            if status { _ = try await CodexLogin.isLoggedIn(executable: bad) }
            else { try await CodexLogin.login(executable: bad) }
            throw CheckFailure(message: "登录异常不应报告为成功")
        } catch let error as CodexLogin.Failure {
            try check(!error.localizedDescription.contains("PRIVATE_CLI_OUTPUT"), "不回显登录内容")
        }
    }
    var remote = URLComponents(url: bad, resolvingAgainstBaseURL: false)!
    remote.host = "remote.invalid"
    do {
        _ = try await CodexLogin.isLoggedIn(executable: remote.url!)
        throw CheckFailure(message: "Reject remote CLI URLs")
    } catch CodexLogin.Failure.missingCLI {}
    let incomplete = try loginFixture(folder, "if [ \"$#\" = 4 ]; then exit 1; fi")
    do {
        try await CodexLogin.login(executable: incomplete)
        throw CheckFailure(message: "登录进程结束后应复核状态")
    } catch CodexLogin.Failure.notConfirmed {}
    do {
        _ = try await CodexLogin.isLoggedIn(executable: folder.appendingPathComponent("missing"))
        throw CheckFailure(message: "缺少命令时应报告安装问题")
    } catch CodexLogin.Failure.missingCLI {}
    let fakeHome = folder.appendingPathComponent("sandbox", isDirectory: true)
    try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let redirect = fakeHome.appendingPathComponent(".codex")
    try FileManager.default.createSymbolicLink(at: redirect, withDestinationURL: folder)
    try expectFailure { _ = try CodexLogin.prepareHome(fakeHome) }
    let unsafe = folder.appendingPathComponent("unprotected", isDirectory: true)
    try FileManager.default.createDirectory(at: unsafe, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unsafe.path)
    try expectFailure { _ = try CodexLogin.prepareHome(unsafe) }
    let mode = try FileManager.default.attributesOfItem(atPath: unsafe.path)[.posixPermissions] as? NSNumber
    try check(mode?.intValue == 0o755, "Never change the permissions on an existing home")
    let testHome = folder.appendingPathComponent("isolated", isDirectory: true)
    let codex = try CodexLogin.prepareHome(testHome)
    try FileManager.default.createSymbolicLink(at: codex.appendingPathComponent("auth.json"), withDestinationURL: folder)
    try expectFailure { _ = try CodexLogin.prepareHome(testHome) }
}

private func loginCancellationTests(_ folder: URL) async throws {
    let slow = try loginFixture(folder, "printf '%s' \"$PWD\" > \"$0.cwd\"; exec /bin/sleep 30")
    do {
        _ = try await CodexLogin.check(executable: slow, timeout: .milliseconds(150))
        throw CheckFailure(message: "缺少检查超时保护")
    } catch CodexLogin.Failure.timeout {}
    // First launch can take longer than the timeout.
    // Wait for the second process to record its cwd before testing cancellation.
    let marker = slow.appendingPathExtension("cwd")
    if FileManager.default.fileExists(atPath:marker.path) { try FileManager.default.removeItem(at:marker) }
    let task = Task { try await CodexLogin.login(executable: slow) }
    defer { task.cancel() }
    for _ in 0..<250 {
        if let bytes = try? Data(contentsOf:marker), !bytes.isEmpty { break }
        try await Task.sleep(for:.milliseconds(20))
    }
    try check(FileManager.default.fileExists(atPath:marker.path),"模拟登录已启动")
    task.cancel()
    do {
        try await task.value
        throw CheckFailure(message: "登录应响应取消")
    } catch is CancellationError {}
    let cwd = try String(contentsOf: slow.appendingPathExtension("cwd"), encoding: .utf8)
    try check(!FileManager.default.fileExists(atPath: cwd), "取消后清理登录工作目录")
}

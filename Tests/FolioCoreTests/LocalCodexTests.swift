import Foundation

func runLocalCodexTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Local CLI \(UUID())",isDirectory:true)
    let account = root.appendingPathComponent("test-account",isDirectory:true)
    try fm.createDirectory(at:account, withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let auth = account.appendingPathComponent("auth.json")
    try Data("fixture".utf8).write(to:auth)
    try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath:auth.path)
    try Data("private".utf8).write(to:account.appendingPathComponent("history"))
    let cli = root.appendingPathComponent("codex")
    let body = #"""
    #!/bin/sh
    set -eu
    test -L "$CODEX_HOME/auth.json"
    test "$CODEX_HOME" != "$HOME/.codex"
    test "$CODEX_SQLITE_HOME" = "$CODEX_HOME"
    test "$(cat "$CODEX_HOME/auth.json")" = fixture
    if cat "$(dirname "$0")/test-account/history" >/dev/null 2>&1; then exit 23; fi
    if (printf 'changed' >> "$CODEX_HOME/auth.json") 2>/dev/null; then exit 22; fi
    test "$HOME" != "$CODEX_HOME"
    test "$HOME" = "$CFFIXED_USER_HOME"
    test "$HOME/" = "$TMPDIR"
    test -d "$TMPDIR"
    case "$1" in
      login) test "$4" = status ;;
      exec) cat >/dev/null
        printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"ARCTEX_OK"}}' '{"type":"turn.completed"}' ;;
      *) exit 33 ;;
    esac
    """#
    try Data(body.utf8).write(to:cli)
    try fm.setAttributes([.posixPermissions:0o700], ofItemAtPath:cli.path)
    try check(!LocalCodex.trusted(cli) && LocalCodex.detect(cli) == nil,"任意 CLI 不可使用本机账号")
    let session = try LocalCodex.fixture(cli,auth:auth)
    let invocation = AIInvocation(provider:.codex,executable:cli,localCodex:session)
    let contents = try Set(fm.contentsOfDirectory(atPath:Portable.temp.path))
    try check(try await CodexLogin.localStatus(session),"复用本机授权时仅检查状态")
    try await AIWriter.test(invocation)
    try check(try contents == Set(fm.contentsOfDirectory(atPath:Portable.temp.path)),"用完即清理只读引用和会话缓存")
    try check(try Data(contentsOf:auth) == Data("fixture".utf8),"本机登录只读")
    try expectFailure { try AIInvocation(provider:.claude,executable:cli,localCodex:session).validate() }
    try expectFailure { try AIInvocation(provider:.codex,executable:cli,apiKey:"dummy",localCodex:session).validate() }
    try expectFailure { try AIInvocation(provider:.codex,executable:cli,model:"sk-" + UUID().uuidString).validate() }
    let symlink = root.appendingPathComponent("redirect")
    try fm.createSymbolicLink(at:symlink,withDestinationURL:auth)
    try expectFailure { _ = try LocalCodex.fixture(cli,auth:symlink) }
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: auth.path)
    try expectFailure { _ = try LocalCodex.fixture(cli, auth: auth) }
    let mode = try fm.attributesOfItem(atPath: auth.path)[.posixPermissions] as? NSNumber
    try check(mode?.intValue == 0o644, "Insecure file permissions must not be modified")
}

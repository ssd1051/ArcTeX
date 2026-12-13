import Foundation
import Darwin

func runOverleafGitTests() async throws {
    let root = Portable.temp.appendingPathComponent("Folio Git \(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = UUID().uuidString
    let projectID = String(repeating: "a", count: 24)
    _ = try OverleafGit(id: projectID, token: marker)
    try await rejectGit(marker) { _ = try OverleafGit(id: "../secret", token: marker) }
    try await rejectGit(marker) { _ = try OverleafGit(id: projectID, token: "") }
    try await rejectGit(marker) { _ = try OverleafGit(id: projectID, token: marker + "\n") }
    for branch in ["main", "master", "unsupported"] {
        try await checkGitBranch(branch, root: root, marker: marker)
    }
    let task = Task {
        try await Task.sleep(for: .milliseconds(50))
        try await OverleafGitRunner.checkDeadline(.seconds(40))
    }
    try await Task.sleep(for: .milliseconds(150))
    task.cancel()
    do { try await task.value; try check(false, "须响应取消") } catch is CancellationError {}
    try await rejectGit(marker) { try await OverleafGitRunner.checkDeadline(.milliseconds(60)) }
    try await OverleafGitRunner.checkCredentialIsolation(marker)
}

private func checkGitBranch(_ branch: String, root: URL, marker: String) async throws {
    let folder = root.appendingPathComponent(branch)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let bare = folder.appendingPathComponent("remote.git")
    let seed = folder.appendingPathComponent("seed")
    try gitFixture(folder, ["init", "-q", "--bare", "-b", branch, bare.path])
    try gitFixture(folder, ["init", "-q", "-b", branch, seed.path])
    try Data("initial".utf8).write(to: seed.appendingPathComponent("main.tex"))
    try Data("keep".utf8).write(to: seed.appendingPathComponent("refs.bib"))
    try gitFixture(seed, ["add", "--", "main.tex", "refs.bib"])
    try gitFixture(seed, ["commit", "-qm", "seed"])
    try gitFixture(seed, ["push", "-q", bare.path, "HEAD"])
    let client = try OverleafGit(testRepository: bare, token: marker)
    let stage = try emptyStage(folder)
    if branch == "unsupported" {
        try await rejectGit(marker) { _ = try await client.download(to: stage) }
        return
    }
    let revision = try await client.download(to: stage)
    try check(revision.count == 40, "返回真实 HEAD")
    try check(try String(contentsOf: stage.appendingPathComponent("main.tex"), encoding: .utf8) == "initial", "真实拉取")
    try await rejectGit(marker) { _ = try await client.download(to: stage) }
    try await rejectGit(marker) { try await client.upload(from: seed, revision: revision, paths: ["main.tex"]) }
    try await rejectGit(marker) { try await client.upload(from: stage, revision: "HEAD", paths: ["main.tex"]) }
    try await checkGitPaths(client, stage: stage, revision: revision, marker: marker)
    let extra = "章节/part [A].tex"
    try FileManager.default.createDirectory(at: stage.appendingPathComponent("章节"), withIntermediateDirectories: false)
    try Data("local".utf8).write(to: stage.appendingPathComponent("main.tex"))
    try Data("private".utf8).write(to: stage.appendingPathComponent("refs.bib"))
    try Data("chapter".utf8).write(to: stage.appendingPathComponent(extra))
    try gitFixture(stage, ["add", "refs.bib"])
    try await client.upload(from: stage, revision: revision, paths: ["main.tex", extra])
    try findNoToken(stage, token: marker)
    try findNoToken(bare, token: marker)
    let second = try emptyStage(folder)
    let revision2 = try await client.download(to: second)
    try check(revision2 != revision, "发布应生成新的远端提交")
    for (path, expected) in [("main.tex","local"), ("refs.bib","keep"), (extra,"chapter")] {
        try check(try String(contentsOf: second.appendingPathComponent(path), encoding: .utf8) == expected, "只发布明确选择的文件")
    }
    try await client.upload(from: second, revision: revision2, paths: ["main.tex"])
    try await checkGitRace(folder, remote: bare, marker: marker)
}

private func checkGitPaths(_ client: OverleafGit, stage: URL, revision: String, marker: String) async throws {
    let link = stage.appendingPathComponent("escape")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: stage.deletingLastPathComponent())
    for path in ["", ".", "..", "../seed/main.tex", ".git/config", "./main.tex", "escape/seed/main.tex",
                 "/etc/passwd", "missing.tex", "bad\nfile", ".GIT/index", "refs.bib/", ":(glob)**"] {
        try await rejectGit(marker) { try await client.upload(from: stage, revision: revision, paths: [path]) }
    }
    try FileManager.default.removeItem(at: link)
}

private func checkGitRace(_ folder: URL, remote: URL, marker: String) async throws {
    let first = try OverleafGit(testRepository: remote, token: marker)
    let second = try OverleafGit(testRepository: remote, token: marker)
    let one = try emptyStage(folder)
    let two = try emptyStage(folder)
    let hash = try await first.download(to: one)
    let other = try await second.download(to: two)
    try Data("coauthor".utf8).write(to: two.appendingPathComponent("main.tex"))
    try await second.upload(from: two, revision: other, paths: ["main.tex"])
    try Data("conflict".utf8).write(to: one.appendingPathComponent("main.tex"))
    try await rejectGit(marker) { try await first.upload(from: one, revision: hash, paths: ["main.tex"]) }
    let final = try emptyStage(folder)
    let last = try await first.download(to: final)
    try check(last != other, "作者版本应保留")
    try check(try String(contentsOf: final.appendingPathComponent("main.tex"), encoding: .utf8) == "coauthor", "禁止覆盖协作者")
    try Data("[core]\n\thooksPath = .\n".utf8).write(to: final.appendingPathComponent(".git/config"))
    try await rejectGit(marker) { try await first.upload(from: final, revision: last, paths: ["main.tex"]) }
}

private func rejectGit(_ marker: String, _ action: () async throws -> Void) async throws {
    do { try await action() }
    catch {
        try check(!error.localizedDescription.contains(marker), "错误信息不可包含令牌")
        return
    }
    throw CheckFailure(message: "危险或冲突操作应拒绝")
}

private func emptyStage(_ folder: URL) throws -> URL {
    let url = folder.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                           attributes: [.posixPermissions: 0o700])
    return url
}

private func findNoToken(_ folder: URL, token: String) throws {
    let fm = FileManager.default
    for path in try fm.subpathsOfDirectory(atPath: folder.path) {
        let url = folder.appendingPathComponent(path)
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
        try check(try Data(contentsOf: url).range(of: Data(token.utf8)) == nil, "令牌不可写盘")
    }
}

func gitFixture(_ folder: URL, _ args: [String]) throws {
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = ["-c", "user.email=fixture@example.invalid", "-c", "user.name=Testing",
                     "-c", "core.hooksPath=/dev/null", "-c", "init.templateDir="] + args
    git.currentDirectoryURL = folder
    git.environment = ExternalProcessHome.environment().merging([
        "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0"
    ]) { _, value in value }
    git.standardInput = FileHandle.nullDevice
    git.standardOutput = FileHandle.nullDevice
    git.standardError = FileHandle.nullDevice
    try git.run()
    git.waitUntilExit()
    try check(git.terminationStatus == 0, "无法创建隔离本地测试仓库")
}

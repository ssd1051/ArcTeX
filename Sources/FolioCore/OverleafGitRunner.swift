import Foundation
import Darwin

enum OverleafGitError: LocalizedError {
    case invalid, temporary, unsafe, changed, transfer, timeout, branch, busy
    var errorDescription: String? {
        switch self {
        case .invalid: return L("Check your Overleaf project ID and Git token.", "请检查 Overleaf 项目 ID 和 Git 令牌。")
        case .temporary:
            return L(
                "Could not create a secure temporary folder for sync. Compare the files again.",
                "无法创建安全的同步临时目录。请重新检查差异。"
            )
        case .unsafe:
            return L(
                "The project has an invalid path, symbolic link, submodule, or file that exceeds the sync limit.",
                "项目中有无效路径、符号链接、子模块或超出同步上限的文件。"
            )
        case .changed:
            return L(
                "The project changed. Compare both versions again before syncing.",
                "项目版本已变化。请重新检查两端差异后再同步。"
            )
        case .transfer:
            return L(
                "Overleaf Git failed. Check your connection, project permissions, Git token, and Git installation, then compare again.",
                "Overleaf Git 操作失败。请检查网络、项目权限、Git 令牌及本机 Git 安装后重新检查差异。"
            )
        case .timeout:
            return L(
                "The Overleaf Git request timed out. Check the project again.",
                "Overleaf Git 请求超时。请重新检查项目状态。"
            )
        case .branch:
            return L(
                "Could not find a main or master branch on Overleaf. Check the repository address.",
                "无法识别 Overleaf 的 main 或 master 分支，请检查仓库地址。"
            )
        case .busy: return L("The project is syncing. Try again in a moment.", "项目正在同步，请稍后再试。")
        }
    }
}

enum OverleafGitRunner {
    private static let options = [
        "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.protectHFS=true",
        "-c", "core.autocrlf=false", "-c", "core.attributesFile=/dev/null", "-c", "gc.auto=0",
        "-c", "submodule.recurse=false", "-c", "credential.helper=", "-c", "credential.username=git",
        "-c", "http.followRedirects=false", "-c", "http.sslVerify=true", "-c", "fetch.fsckObjects=true",
        "-c", "user.name=ArcTeX", "-c", "user.email=arctex@users.invalid",
        "-c", "commit.gpgSign=false", "-c", "push.gpgSign=false"
    ]

    // Never generate a script containing a credential. Git supplies the prompt
    // as a single argument. A redirect or foreign host must not get an answer.
    private static let prompt = #"""
    #!/bin/sh
    case "$1" in
      "Username for 'https://git.overleaf.com': "*) printf '%s\n' git ;;
      "Password for 'https://git@git.overleaf.com': "*) printf '%s\n' "$FOLIO_OVERLEAF_TOKEN" ;;
      *) exit 1 ;;
    esac
    """#

    static func run(_ arguments: [String], in folder: URL, token: String? = nil,
                    local: Bool = false) async throws -> Data {
        try Portable.requireLocal(folder)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = options + arguments
        process.currentDirectoryURL = folder
        process.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "C", "LC_ALL": "C",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_TERMINAL_PROMPT": "0", "GIT_LITERAL_PATHSPECS": "1", "GIT_NO_REPLACE_OBJECTS": "1",
            "GIT_ALLOW_PROTOCOL": local ? "file" : "https",
            "GIT_CEILING_DIRECTORIES": folder.deletingLastPathComponent().path
        ]
        guard let token, !local else { return try await execute(process, timeout: .seconds(90)) }
        return try await withPrompt(token: token) { helper in
            // Expose only the private helper by name, even when the volume name has spaces.
            let parent = helper.deletingLastPathComponent().path
            guard !parent.contains(":") else { throw OverleafGitError.temporary }
            process.environment?["PATH"] = parent + ":/usr/bin:/bin:/usr/sbin:/sbin"
            process.environment?["GIT_ASKPASS"] = helper.lastPathComponent
            process.environment?["FOLIO_OVERLEAF_TOKEN"] = token
            return try await execute(process, timeout: .seconds(90))
        }
    }

    private static func withPrompt<T>(token: String, perform: (URL) async throws -> T) async throws -> T {
        let fm = FileManager.default
        try Portable.requireLocal(Portable.temp)
        let directory = Portable.temp.appendingPathComponent("folio-auth-\(UUID())")
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { throw OverleafGitError.temporary }
        defer { try? fm.removeItem(at: directory) }
        let helper = directory.appendingPathComponent("askpass")
        guard fm.createFile(atPath: helper.path, contents: Data(prompt.utf8), attributes: [.posixPermissions: 0o700])
        else { throw OverleafGitError.temporary }
        return try await perform(helper)
    }

    private static func execute(_ process: Process, timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        try Portable.requireLocal(Portable.temp)
        // A separate home prevents Git/cURL from reading personal .netrc or
        // config files, including any untrusted files in a downloaded tree.
        let home = Portable.temp.appendingPathComponent("ArcTeX-Git-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let base = process.environment ?? ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.environment = base.merging(ExternalProcessHome.environment(home: home)) { _, safe in safe }
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let fd = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { throw OverleafGitError.transfer }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do { try process.run() } catch { throw OverleafGitError.transfer }
        defer {
            if process.isRunning { stop(process) }
            try? pipe.fileHandleForReading.close()
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw OverleafGitError.timeout }
            let running = process.isRunning
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                guard data.count + n <= 8_388_608 else { throw OverleafGitError.unsafe }
                data.append(contentsOf: buffer.prefix(n))
                continue
            }
            if n < 0 && errno != EAGAIN && errno != EINTR { throw OverleafGitError.transfer }
            if !running { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else { throw OverleafGitError.transfer }
        return data
    }

    private static func stop(_ task: Process) {
        let pid = task.processIdentifier
        guard pid > 0, task.isRunning else { return }
        let target = getpgid(pid) == pid ? -pid : pid
        Darwin.kill(target, SIGKILL)
    }

    #if CHECK
    static func checkDeadline(_ timeout: Duration) async throws {
        let job = Process()
        job.currentDirectoryURL = Portable.temp
        job.executableURL = URL(fileURLWithPath: "/bin/sleep")
        job.arguments = ["8"]
        _ = try await execute(job, timeout: timeout)
    }

    static func checkCredentialIsolation(_ marker: String) async throws {
        try await withPrompt(token: marker) { url in
            guard try Data(contentsOf: url).range(of: Data(marker.utf8)) == nil else { throw OverleafGitError.unsafe }
            let helper = Process()
            helper.currentDirectoryURL = Portable.temp
            helper.executableURL = url
            helper.arguments = ["Password for 'https://git@git.overleaf.com': "]
            helper.environment = ["FOLIO_OVERLEAF_TOKEN": marker]
            guard try await execute(helper, timeout: .seconds(2)) == Data((marker + "\n").utf8)
            else { throw OverleafGitError.unsafe }
        }
    }
    #endif
}

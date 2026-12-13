import Darwin
import Foundation

struct BuildResult: Sendable {
    let pdf: Data
    let log: String
    let seconds: Double
    let fast: Bool
    let sync: SyncIndex?
    let auxiliary: Data?
    let imageCount: Int
    let logTruncated: Bool
}

private struct EngineFailure: LocalizedError {
    let detail: String
    let mayRetry: Bool
    init(_ detail: String, mayRetry: Bool = false) {
        self.detail = detail
        self.mayRetry = mayRetry
    }
    var errorDescription: String? { detail }
}

enum TeXEngine {
    static var executable: URL? {
        let home = Portable.home.path
        let paths = [
            "/opt/homebrew/bin/tectonic", "/usr/local/bin/tectonic",
            "\(home)/.cargo/bin/tectonic", "\(home)/.local/bin/tectonic"
        ]
        return paths.first(where: FileManager.default.isExecutableFile(atPath:))
            .map { URL(fileURLWithPath: $0) }
    }

    static func compile(main: URL, fast: Bool = false, cache: URL? = nil) async throws -> BuildResult {
        try Task.checkCancellation()
        guard let binary = executable else {
            throw EngineFailure(L(
                "Tectonic is missing. Run brew install tectonic in Terminal and compile again.",
                "未找到 Tectonic。请在终端运行 brew install tectonic，安装后重新编译。"
            ))
        }
        let fm = FileManager.default
        guard main.isFileURL, main.pathExtension.lowercased() == "tex",
              fm.isReadableFile(atPath: main.path),
              (try? main.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw EngineFailure(L(
                "Could not read the LaTeX main file. Choose a valid .tex file.",
                "无法读取 LaTeX 主文件，请选择有效的 .tex 文件。"
            ))
        }
        try Portable.requireLocal(main)
        try Portable.requireLocal(Portable.temp)
        let output = TeXStorage.current.temporaryDirectory.appendingPathComponent("Folio-build-\(UUID().uuidString)")
        try fm.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: output) }
        let start = ProcessInfo.processInfo.systemUptime
        if fast {
            do {
                if let workspace = try FastWorkspace(main: main, binary: binary, scratch: output, cache: cache) {
                    return try await workspace.compile(started: start)
                }
            } catch is CancellationError { throw CancellationError() }
            catch let error as EngineFailure where !error.mayRetry { throw error }
            catch { try Task.checkCancellation() } // Retry with Tectonic's original input path and options.
        }
        let result = try await typeset(main: main, binary: binary, output: output, options: ["--keep-intermediates"])
        return BuildResult(pdf: result.pdf, log: result.log, seconds: ProcessInfo.processInfo.systemUptime - start, fast: false,
                           sync: result.sync, auxiliary: result.auxiliary, imageCount: 0, logTruncated: result.logTruncated)
    }

    static func typeset(main: URL, binary: URL, output: URL, options: [String] = [], original: URL? = nil) async throws -> BuildResult {
        let start = ProcessInfo.processInfo.systemUptime
        let transcript = output.appendingPathComponent("compiler.txt")
        try Data().write(to: transcript, options: .withoutOverwriting)
        let logFile = try FileHandle(forUpdating: transcript)
        defer { try? logFile.close() }
        let process = Process()
        process.executableURL = binary
        process.currentDirectoryURL = main.deletingLastPathComponent()
        process.arguments = ["--untrusted", "--synctex", "--color", "never", "--outdir", output.path] + options + [main.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logFile
        process.standardError = logFile

        // A new Tectonic installation downloads hundreds of small files on its first run.
        try await run(process, timeout: .seconds(600))
        let length = try logFile.seekToEnd()
        let limit = UInt64(64 * 1024)
        try logFile.seek(toOffset: length > limit ? length - limit : 0)
        let marker = length > limit ? L("[Log truncated]\n", "[日志截断]\n") : ""
        let log = marker + String(decoding: try logFile.readToEnd() ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else { throw diagnostic(for: log) }
        let pdfURL = output.appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".pdf")
        guard let pdf = try? Data(contentsOf: pdfURL), pdf.starts(with: "%PDF-".utf8) else {
            throw EngineFailure(L(
                "No PDF was generated. Check that the document has content to typeset.\n\(log)",
                "未生成 PDF，请检查正文中是否有可排版的内容。\n\(log)"
            ))
        }
        try Task.checkCancellation()
        let sync = SyncIndex(output: output, input: main, original: original ?? main)
        let auxURL = pdfURL.deletingPathExtension().appendingPathExtension("aux")
        let info = try? auxURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        let canRead = info?.isRegularFile == true && info?.isSymbolicLink != true && (info?.fileSize ?? 0) <= 4_194_304
        let aux = canRead ? try? Data(contentsOf: auxURL) : nil
        return BuildResult(pdf: pdf, log: log, seconds: ProcessInfo.processInfo.systemUptime - start, fast: false,
                           sync: sync, auxiliary: aux, imageCount: 0, logTruncated: length > limit)
    }

    private static func diagnostic(for log: String) -> EngineFailure {
        let signals = ["failed to download", "error sending request", "network error",
                       "could not resolve", "could not fetch", "failed to fetch", "timed out"]
        let network = signals.contains(where: log.localizedCaseInsensitiveContains)
        let hint = network
            ? L("Could not download TeX resources. Check your connection and try again.", "下载 TeX 资源失败，请检查网络后重试。")
            : L("Compilation failed. See the log below.", "编译失败，请查看下方日志。")
        return EngineFailure("\(hint)\n\(log)", mayRetry: !network)
    }

    static func run(_ process: Process, timeout: Duration) async throws {
        try Task.checkCancellation()
        TeXStorage.current.configure(process)
        process.qualityOfService = .userInitiated
        let deadline = ContinuousClock.now + timeout
        do {
            try process.run()
        } catch {
            throw EngineFailure(L(
                "Could not start the compiler.\n\(error.localizedDescription)",
                "无法启动编译器。\n\(error.localizedDescription)"
            ))
        }
        do {
            while process.isRunning {
                guard ContinuousClock.now < deadline else {
                    throw EngineFailure(L(
                        "Compilation timed out. Check for stalled package downloads or commands that loop.",
                        "编译超时。请检查宏包下载或文档中的循环命令。"
                    ))
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            try Task.checkCancellation()
        } catch {
            if process.isRunning {
                process.terminate()
                await Task.detached {
                    for _ in 0..<10 where process.isRunning {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    // Foundation can lose the run-loop wakeup when a child exits
                    // during cancellation. Never block the executor in waitUntilExit.
                    for _ in 0..<25 where process.isRunning {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }.value
            }
            throw error
        }
    }
}

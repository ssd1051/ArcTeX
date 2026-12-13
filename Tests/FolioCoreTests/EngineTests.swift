import Foundation
import PDFKit

func runEngineTests() async throws {
    let fm = FileManager.default
    let project = Portable.temp.appendingPathComponent("论文 测试 \(UUID().uuidString)")
    let section = project.appendingPathComponent("chapters/intro.tex")
    let main = project.appendingPathComponent("-文章 main.tex")
    try fm.createDirectory(at: section.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: project) }

    try check(TeXEngine.executable != nil, "测试需要安装 Tectonic")
    try await expectEngineFailure("main file") { _ = try await TeXEngine.compile(main: main) }
    let source = #"""
    \documentclass{article}
    \usepackage{graphicx}
    \begin{document}
    \input{chapters/intro}
    \end{document}
    """#
    try source.write(to: main, atomically: true, encoding: .utf8)
    try Data("FolioTest".utf8).write(to: section)
    let existing = main.deletingPathExtension().appendingPathExtension("pdf")
    try Data("must survive".utf8).write(to: existing)
    let before = try fm.subpathsOfDirectory(atPath: project.path).sorted()
    let result = try await TeXEngine.compile(main: main)
    let document = PDFDocument(data: result.pdf)
    try check(document?.pageCount == 1, "Tectonic 应生成单页 PDF")
    try check(document?.string?.contains("FolioTest") == true, "分文件内容应出现在预览中")
    try check(result.seconds > 0 && !result.log.isEmpty, "预览应包含实际耗时和日志")

    try Data(#"\unknownFolioCommand"#.utf8).write(to: section)
    // Tectonic reports the \input argument as supplied, without appending .tex.
    try await expectEngineFailure("chapters/intro:1:") { _ = try await TeXEngine.compile(main: main) }
    try check(try fm.subpathsOfDirectory(atPath: project.path).sorted() == before, "编译不能污染项目")
    try check(try Data(contentsOf: existing) == Data("must survive".utf8), "预览不能覆盖原 PDF")
    try check(try String(contentsOf: main, encoding: .utf8) == source, "编译不能更改源文件")
    try result.pdf.write(to: project.appendingPathComponent("slide.pdf"))
    try Data(#"\includegraphics[width=.4\linewidth]{slide.pdf}"#.utf8).write(to: section)
    let included = try await TeXEngine.compile(main: main)
    try check(PDFDocument(data: included.pdf)?.pageCount == 1, "支持编译包含单页 PDF 插图的文章")
    try await testEngineInterruptions()
}

private func testEngineInterruptions() async throws {
    func sleeper() -> Process {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/bin/sleep")
        command.arguments = ["10"]
        return command
    }

    let missing = Process()
    missing.executableURL = URL(fileURLWithPath: "/missing-\(UUID())")
    try await expectEngineFailure("Could not start the compiler") {
        try await TeXEngine.run(missing, timeout: .seconds(1))
    }
    let slow = sleeper()
    try await expectEngineFailure("timed out") {
        try await TeXEngine.run(slow, timeout: .milliseconds(100))
    }
    try check(!slow.isRunning, "超时时应回收编译进程")
    let cancelled = sleeper()
    let worker = Task { try await TeXEngine.run(cancelled, timeout: .seconds(10)) }
    try await Task.sleep(for: .milliseconds(100))
    worker.cancel()
    do {
        try await worker.value
        try check(false, "取消应抛出 CancellationError")
    } catch is CancellationError {
        try check(!cancelled.isRunning, "取消后应回收编译进程")
    }
}

private func expectEngineFailure(_ text: String, _ run: () async throws -> Void) async throws {
    do {
        try await run()
    } catch {
        try check(error.localizedDescription.contains(text), "缺少诊断「\(text)」\n\(error.localizedDescription)")
        return
    }
    try check(false, "应返回编译错误「\(text)」")
}

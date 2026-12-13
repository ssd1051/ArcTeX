import Foundation
import PDFKit

func runFastEngineTests() async throws {
    let fm = FileManager.default
    let base = Portable.temp.appendingPathComponent("Fast-\(UUID())")
    let root = base.appendingPathComponent("论文 空格")
    let cache = base.appendingPathComponent("private-cache")
    let main = root.appendingPathComponent("article name.tex")
    let input = root.appendingPathComponent("sections/test.tex")
    try fm.createDirectory(at: input.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let src = #"""
    \documentclass{article}
    \usepackage{graphicx}
    \begin{document}
    \input{sections/test}
    See Section~\ref{test}.
    \end{document}
    """#
    try Data(src.utf8).write(to: main)
    let chapter = #"\section{Methods}\label{test} "#
    try Data((chapter + "First").utf8).write(to: input)
    let before = try fm.subpathsOfDirectory(atPath: root.path).sorted()
    func run() async throws -> BuildResult {
        try await TeXEngine.compile(main: main, fast: true, cache: cache)
    }
    let first = try await run()
    try check(first.sync?.destination(file: input, line: 1)?.line == 1, "冷编译应将同步索引映射到原项目")
    try check(first.auxiliary != nil, "可供局部预览使用的文献和引用信息")
    try check(first.fast && first.log.contains("Rerunning TeX"), "冷启动使用完整遍数")
    try Data((chapter + "Second").utf8).write(to: input)
    let next = try await run()
    try check(next.sync?.destination(file: input, line: 1)?.page == 0, "热编译保留同步数据")
    try check(next.fast && next.log.contains("cache hit") && !next.log.contains("Rerunning TeX"), "稳定时只排版一次")
    try check(PDFDocument(data: next.pdf)?.string?.contains("Second") == true, "读取新正文而非复用旧 PDF")
    let output = try await TeXEngine.compile(main: main)
    try check(output.sync?.destination(file: input, line: 1)?.line == 1, "完整编译也应生成 SyncTeX")
    try check(!output.fast && PDFDocument(data: next.pdf)?.string == PDFDocument(data: output.pdf)?.string,
              "正常编译与快速编译文字一致")
    try Data((#"\section{New} "# + chapter).utf8).write(to: input)
    let changed = try await run()
    let content = PDFDocument(data: changed.pdf)?.string ?? ""
    try check(content.contains("Section 2") && !content.contains("??"), "引用编号变化必须重新排版")
    try check(try Workspace.read(main) == src, "作者原稿未变")
    try check(try fm.subpathsOfDirectory(atPath: root.path).sorted() == before, "不在原项目产生临时数据")
    let aux = root.appendingPathComponent("article name.aux")
    try Data("% Existing".utf8).write(to: aux)
    let protected = try await run()
    try check(!protected.fast, "已有自定义辅助文件走原始编译")
    try check(try Data(contentsOf: aux) == Data("% Existing".utf8), "不覆盖原有辅助文件")
    try fm.removeItem(at: aux)
    try testCompressionInjection()
    try await testBibliography(root: root, cache: cache)
}

private func testCompressionInjection() throws {
    let simple = "\\documentclass{article}\n\\begin{document}\nHello\n\\end{document}"
    let prepared = FastWorkspace.acceleratedSource(simple)
    try check(prepared?.contains("dvipdfmx:config z 1") == true, "启用无损快速压缩")
    try check(prepared?.components(separatedBy: "\n").count == simple.components(separatedBy: "\n").count,
              "保留报错行号")
    try check(FastWorkspace.acceleratedSource("% \\begin{document}") == nil, "不改注释")
    try check(FastWorkspace.acceleratedSource("hello") == nil, "非标准入口降级")
    try check(FastWorkspace.acceleratedSource(simple + "\\special{dvipdfmx:config z 3}") == nil, "尊重作者配置")
}

private func testBibliography(root: URL, cache: URL) async throws {
    let main = root.appendingPathComponent("paper.tex")
    let bib = root.appendingPathComponent("refs.bib")
    let source = #"""
    \documentclass{article}
    \begin{document}
    Text \cite{paper}
    \bibliographystyle{plain}
    \bibliography{refs}
    \end{document}
    """#
    try Data(source.utf8).write(to: main)
    let ref = "@book{paper, title={FolioReference}, author={Test, One}, publisher={Books}, year={2025}}"
    try Data(ref.utf8).write(to: bib)
    _ = try await TeXEngine.compile(main: main, fast: true, cache: cache)
    try Data(ref.replacingOccurrences(of: "FolioReference", with: "RevisedTitle").utf8).write(to: bib)
    let next = try await TeXEngine.compile(main: main, fast: true, cache: cache)
    let text = PDFDocument(data: next.pdf)?.string?.lowercased() ?? ""
    try check(text.contains("revisedtitle") && !text.contains("folioreference"), "修改 .bib 后不能使用旧 .bbl")
}

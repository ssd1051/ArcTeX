import Foundation
import PDFKit

func runSyncTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Sync 测试 \(UUID())")
    defer { try? fm.removeItem(at: root) }
    let original = root.appendingPathComponent("project/main 中文.tex")
    let source = root.appendingPathComponent("project/chapters/paper.tex")
    let input = root.appendingPathComponent("mirror/main 中文.tex")
    let output = root.appendingPathComponent("out")
    for url in [source.deletingLastPathComponent(), input.deletingLastPathComponent(), output] {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }
    let paper = #"""
    \documentclass[twocolumn]{article}
    \usepackage{xeCJK}
    \setCJKmainfont{FandolSong-Regular.otf}
    \begin{document}
    MainHeading

    \input{chapters/paper}
    \newpage
    MainRightSide.

    MainRightSecond.
    \newpage
    MainPageTwo.
    \end{document}
    """#
    let chapter = #"""
    \section{Heading}
    Alpha, beta and one long sentence
    and next line from TeX again.
    And a third one finishes off.

    Now a new line, 你好世界。

    \begin{equation}
      f(x)=x^2+6.
    \end{equation}
    AfterEquation.

    \noindent Right here.

    More here.
    """#
    for name in [input, original] { try Data(paper.utf8).write(to: name) }
    try Data(chapter.utf8).write(to: source)
    try fm.createSymbolicLink(at: input.deletingLastPathComponent().appendingPathComponent("chapters"),
                              withDestinationURL: source.deletingLastPathComponent())
    try check(SyncIndex(output: output, input: input, original: original) == nil, "缺少同步文件时安全跳过")
    try await compileSyncFixture(input, output)
    guard let index = SyncIndex(output: output, input: input, original: original) else {
        throw CheckFailure(message: "无法读取 Tectonic 生成的 SyncTeX")
    }
    try check(!index.spots.isEmpty && index.spots.allSatisfy { $0.page >= 0 && $0.line > 0 }, "有效映射")
    guard let pdf = PDFDocument(url: output.appendingPathComponent("main 中文.pdf")) else {
        throw CheckFailure(message: "测试 PDF 无法阅读")
    }
    let examples = [(0, original, 5, "MainHeading"), (0, original, 9, "MainRightSide"),
                    (0, original, 11, "MainRightSecond"), (1, original, 13, "MainPageTwo"),
                    (0, source, 1, "Heading"), (0, source, 2, "Alpha"), (0, source, 3, "again"),
                    (0, source, 4, "finishes"), (0, source, 6, "你好世界"),
                    (0, source, 11, "AfterEquation"), (0, source, 13, "Right here"),
                    (0, source, 15, "More here")]
    for (pageNumber, file, line, word) in examples {
        guard let page = pdf.page(at: pageNumber),
              let found = pdf.findString(word, withOptions: []).last(where: { $0.pages.first === page }) else {
            throw CheckFailure(message: "找不到测试文字 \(word)")
        }
        let bounds = found.bounds(for: page)
        let point = CGPoint(x: bounds.midX, y: page.bounds(for: .mediaBox).maxY - bounds.midY)
        let target = index.source(page: pageNumber, point: point)
        try check(target?.file.standardizedFileURL == file.standardizedFileURL && target?.line == line,
                  "\(word) 逆向映射需为 \(line)，实际 \(String(describing: target))")
        let forward = index.destination(file: file, line: line)
        try check(forward?.page == pageNumber && forward?.line == line, "\(word) 正向映射")
        if line != 3 { try check(abs((forward?.rect.midY ?? 0) - point.y) < 10, "行位置 \(word)") }
    }
    let math = index.destination(file: source, line: 9)
    try check(math?.page == 0 && abs((math?.rect.midY ?? 0) - 234) < 12, "公式定位")
    try check(index.source(page: 0, point: CGPoint(x: 180, y: 234))?.line == 9, "公式反查")
    try check(index.source(page: -1, point: .zero) == nil && index.source(page: 12, point: .zero) == nil, "拒绝无效页码")
    try check(index.destination(file: root, line: 0) == nil, "拒绝无效位置")
    try check(index.destination(file: root, line: 1) == nil, "拒绝未知文件")
    try testSyncPaths(input, original, root)
}

private func compileSyncFixture(_ input: URL, _ output: URL) async throws {
    guard let binary = TeXEngine.executable else { throw CheckFailure(message: "缺 Tectonic") }
    let task = Process()
    task.executableURL = binary
    task.currentDirectoryURL = input.deletingLastPathComponent()
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    task.arguments = ["--untrusted", "--synctex", "--outdir", output.path, input.path]
    try await TeXEngine.run(task, timeout: .seconds(90))
    try check(task.terminationStatus == 0, "SyncTeX 测试文稿编译")
}

private func testSyncPaths(_ input: URL, _ original: URL, _ root: URL) throws {
    let fm = FileManager.default
    let header = #"""
    SyncTeX Version:1
    Input:1:\#(input.path)
    Input:2:../outside.tex
    Input:3:\#(root.path)/outside.tex
    Input:4:escape.tex
    Input:5:chapters/paper.tex
    Input:6:chapters/abstract.tex
    Input:7:chapters/abstract.tex
    Output:pdf
    Magnification:1000
    Unit:1
    X Offset:0
    Y Offset:0
    Content:
    {1
    (1,5:4736287,8865055:3123440,454820,135003
    )
    (2,3:4736287,9865055:3123440,454820,135003
    )
    (3,3:4736287,10865055:3123440,454820,135003
    )
    (4,3:4736287,11865055:3123440,454820,135003
    )
    (5,4:4736287,12865055:3123440,454820,135003
    )
    }1
    Postamble:
    """#
    let abstract = original.deletingLastPathComponent().appendingPathComponent("chapters/abstract.tex")
    try Data("Deferred macro content".utf8).write(to: abstract)
    let external = root.appendingPathComponent("outside.tex")
    try Data("\n\nEvil".utf8).write(to: external)
    try fm.createSymbolicLink(at: original.deletingLastPathComponent().appendingPathComponent("escape.tex"),
                              withDestinationURL: external)
    let file = root.appendingPathComponent("main 中文.synctex")
    try Data(header.utf8).write(to: file)
    let index = SyncIndex(output: root, input: input, original: original)
    try check(index?.spots.count == 2, "拒绝越界、链接跳转和非项目路径")
    try check(index?.spots.last?.file.lastPathComponent == "paper.tex", "相对章节路径")
    try check(index?.inputFiles.map(\.lastPathComponent) == ["main 中文.tex", "paper.tex", "abstract.tex"],
              "保留没有几何数据的有效输入，去除重复、越界及符号链接")
    let derived = SyncIndex(spots: index?.spots ?? [])
    try check(derived.inputFiles.count == 2, "合成索引从定位点推导来源")
    let unpositioned = header.components(separatedBy: "{1")[0] + "{1\n}1\nPostamble:\n"
    try Data(unpositioned.utf8).write(to: file)
    let tagsOnly = SyncIndex(output: root, input: input, original: original)
    try check(tagsOnly?.spots.isEmpty == true && tagsOnly?.inputFiles.count == 3, "全部宏延迟时仍可按来源回退")
    try Data("malformed".utf8).write(to: file)
    try check(SyncIndex(output: root, input: input, original: original) == nil, "错误格式无法定位")
    try fm.removeItem(at: file)
    try Data([0x1f,0x8b,0xff,0x01]).write(to: file.appendingPathExtension("gz"))
    try check(SyncIndex(output: root, input: input, original: original) == nil, "损坏的压缩数据")
}

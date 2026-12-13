import Foundation

private let testFigurePath = "figures/slide-02a1B5.pdf"

private func expectFigureFailure(_ operation: () throws -> Void, _ message: String) throws {
    do { try operation() } catch { return }
    try check(false, message)
}

private func figureResult(_ original: String, _ selected: NSRange, replacing: Bool = true) throws -> String {
    let change = try FigureEdit.plan(in: original, selection: selected, path: testFigurePath)
    try check(change.isReplacement == replacing, "应正确区分插入和替换")
    return (original as NSString).replacingCharacters(in: change.range, with: change.replacement)
}

func runFigureTests() throws {
    let prefix = "标题 🌅 e\u{301}\n"
    let command = #"\includegraphics[width=\linewidth]{figures/slide-02a1B5.pdf}"#
    let insert = NSRange(location: prefix.utf16.count, length: 0)
    try check(try figureResult(prefix + "后", insert, replacing: false) == prefix + command + "后", "中文和代理对后的插入")
    let original = prefix + "图中内容 ✌️。"
    let selection = (original as NSString).range(of: "图中内容 ✌️")
    try check(try figureResult(original, selection) == prefix + command + "。", "替换纯文本选区")
    try testFigureReplacement(prefix)
    try testFigureComments()
    try testFigureReferences()
    try testGraphicsPackage()
    for invalid in [NSRange(location: 1, length: 0), NSRange(location: 0, length: 3),
                    NSRange(location: -1, length: 0), NSRange(location: 1, length: Int.max),
                    NSRange(location: NSNotFound, length: 0)] {
        try expectFigureFailure({ _ = try figureResult("🌊", invalid) }, "拒绝非法选区 \(invalid)")
        try check(FigureEdit.imagePath(in: "🌊", selection: invalid) == nil, "非法选区没有图像")
    }
    for path in ["", "../x.pdf", "figures/../a.pdf", "/tmp/x.pdf", "x}\\bad{.pdf", "a.png"] {
        try expectFigureFailure({
            _ = try FigureEdit.plan(in: prefix, selection: insert, path: path)
        }, "拒绝非法路径 \(path)")
    }
}

private func testFigureReferences() throws {
    let nested = #"图片/前缀 {甲}/\detokenize{云🌥.pdf}"#
    let graphic = #"\includegraphics*[trim={0 1 0 2},clip]{\#(nested)}"#
    let lines = [
        "天气 🌦", "% " + commandForTests, graphic, #"\\includegraphics{hidden}"#,
        #"\includegraphics % 忽略这个注释"#, "{\(testFigurePath)}", commandForTests,
        #"\includegraphics{未完成"#
    ]
    let text = lines.joined(separator: "\r\n")
    let source = text as NSString
    let selected = source.range(of: graphic)
    let cursor = NSRange(location: selected.location + 4, length: 0)
    for range in [selected, cursor, source.range(of: nested)] {
        try check(FigureEdit.imagePath(in: text, selection: range) == nested, "保留嵌套参数及中文原文")
    }
    for range in [source.range(of: "天气"), source.range(of: "忽略这个注释"), source.range(of: "未完成"),
                  source.range(of: commandForTests), NSRange(location: 0, length: source.length)] {
        try check(FigureEdit.imagePath(in: text, selection: range) == nil, "排除注释、无关位置和多图选区")
    }
    try check(FigureEdit.referencedPaths(in: text) == [nested, testFigurePath, testFigurePath],
              "排除注释，保留文件内的引用顺序与重复次数")
    let images = FigureEdit.images(in: text)
    try check(images.map(\.path) == [nested, testFigurePath, testFigurePath], "图片列表保留每个引用")
    let commands = images.map { source.substring(with: $0.range) }
    try check(commands == [graphic, lines[4] + "\r\n" + lines[5], commandForTests],
              "命令范围须包含星号、选项、跨行注释和完整参数")
    for image in images {
        try check(FigureEdit.imagePath(in: text, selection: image.range) == image.path, "通过图片列表定位整条命令")
    }
    try check(FigureEdit.images(in: "% " + graphic).isEmpty, "图片列表跳过注释命令")
    try check(FigureEdit.referencedPaths(in: "这段没有图") == [], "纯文本没有图像引用")
}

private func testFigureReplacement(_ prefix: String) throws {
    let old = #"\includegraphics*[width=.7\linewidth, trim={0 1 2 3}, clip]{旧文件 📊.png}"#
    let fullText = prefix + old + " % 保留说明\n"
    let expected = fullText.replacingOccurrences(of: "旧文件 📊.png", with: testFigurePath)
    for range in [(fullText as NSString).range(of: old), (fullText as NSString).range(of: "旧文件 📊.png"),
                  NSRange(location: prefix.utf16.count + 2, length: 0),
                  NSRange(location: prefix.utf16.count + old.utf16.count, length: 0)] {
        try check(try figureResult(fullText, range) == expected, "选中命令或在命令内使用时只改路径")
    }
    let options = #"""
    \includegraphics [
      width={\dimexpr\linewidth-2cm}, page = 19 ,trim={5 1 5 2},clip
    ] % 后面的图
    {旧图.pdf}
    """#
    let updated = options.replacingOccurrences(of: "19", with: "1").replacingOccurrences(of: "旧图.pdf", with: testFigurePath)
    try check(try figureResult(options, .init(location: 5, length: 0)) == updated, "单页 PDF 修正页码，保留排版和注释")
    let brace = #"\includegraphics[width=8cm,page={12}]{plots/{prefix}a}"#
    let result = try figureResult(brace, .init(location: 10, length: 0))
    try check(result == #"\includegraphics[width=8cm,page={1}]{figures/slide-02a1B5.pdf}"#, "处理嵌套的大括号")
    let multi = old + "\n" + old
    try check(try figureResult(multi, NSRange(location: 0, length: multi.utf16.count)) == commandForTests, "跨命令选区替换为整幅新图")
}

private var commandForTests: String { #"\includegraphics[width=\linewidth]{figures/slide-02a1B5.pdf}"# }

private func testFigureComments() throws {
    let text = "% \\includegraphics[width=6cm]{old.pdf}\n"
    try expectFigureFailure({ _ = try figureResult(text, .init(location: 5, length: 0)) }, "注释中拒绝插入无效命令")
    let escaped = #"\% \includegraphics{file.pdf}"#
    try check(try figureResult(escaped, .init(location: 8, length: 0)) ==
              escaped.replacingOccurrences(of: "file.pdf", with: testFigurePath), "转义百分号仍可插图")
    let escapedCommand = #"\\includegraphics{file.pdf}"#
    let whereToInsert = NSRange(location: 6, length: 0)
    try check(try figureResult(escapedCommand, whereToInsert, replacing: false) ==
              (escapedCommand as NSString).replacingCharacters(in: whereToInsert, with: commandForTests), "双反斜杠不是命令")
}

private func testGraphicsPackage() throws {
    let main = "\\documentclass{article}\r\n% \\usepackage{graphicx}\r\n\\begin{document}\r\n\\end{document}"
    try check(FigureEdit.needsGraphics(main), "注释不能被当成已导入")
    let loaded = try FigureEdit.addingGraphics(to: main)
    try check(loaded == main.replacingOccurrences(of: "\\begin", with: "\\usepackage{graphicx}\r\n\\begin"), "补包并保留 CRLF")
    try check(try FigureEdit.addingGraphics(to: loaded) == loaded, "重复补包是幂等的")
    for package in [#"\RequirePackage[demo]{graphicx}"#, #"\usepackage { a, graphicx ,b }"#,
                    "\\usepackage % 分行\n [pdftex] % 说明\n {graphicx}"] {
        try check(!FigureEdit.needsGraphics(package + "\n" + main), "已有 graphicx 包应识别")
    }
    let inline = #"\documentclass{article}\begin {document}\usepackage{graphicx}"#
    try check(FigureEdit.needsGraphics(inline), "正文中的 usepackage 不属于导言区")
    let fixed = try FigureEdit.addingGraphics(to: inline)
    try check(fixed.contains("\n\\usepackage{graphicx}\n\\begin"), "同一行内导言区的换行")
    try expectFigureFailure({ _ = try FigureEdit.addingGraphics(to: "% \\begin{document}\n") }, "主文稿缺少正文入口")
}

#if FIGURE_STANDALONE
@main private enum FigureTestMain {
    static func main() throws { try runFigureTests(); print("Figure tests passed") }
}
#endif

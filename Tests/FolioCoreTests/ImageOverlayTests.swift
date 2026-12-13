import Foundation
import CoreGraphics
import ImageIO
import PDFKit

private func overlayFixturePNG(width: Int, red: CGFloat) throws -> Data {
    let data = NSMutableData()
    guard let context = CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
                                  bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let output = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw UserIssue("合成 PNG 初始化失败") }
    context.setFillColor(red: red, green: 0.3, blue: 0.6, alpha: 0.6)
    context.fill(CGRect(x: 0, y: 0, width: width, height: width))
    guard let image = context.makeImage() else { throw UserIssue("合成图形失败") }
    CGImageDestinationAddImage(output, image, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
    guard CGImageDestinationFinalize(output) else { throw UserIssue("合成 PNG 写入失败") }
    return data as Data
}

func runImageOverlayTests() async throws {
    let fm = FileManager.default
    let base = Portable.temp.appendingPathComponent("Overlay-\(UUID())")
    defer { try? fm.removeItem(at: base) }
    let root = base.appendingPathComponent("author")
    let input = root.appendingPathComponent("main.tex")
    let cache = base.appendingPathComponent("cache")
    let child = root.appendingPathComponent("chapters/嵌套/part.tex")
    let picture = root.appendingPathComponent("figures/photos.png")
    try fm.createDirectory(at: child.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createDirectory(at: picture.deletingLastPathComponent(), withIntermediateDirectories: true)
    let mainText = #"""
    \documentclass{article}
    \usepackage{graphicx}
    \begin{document}
    \includegraphics[width=.3\linewidth]{figures/photos.png}
    \input{chapters/intro}
    \end{document}
    """#
    let childText = #"""
    % 😸 图像
    \includegraphics[width=.25\linewidth]{figures/photos.png}
    \includegraphics{figures/small.png}
    % \includegraphics{figures/photos.png}
    """#
    try Data(mainText.utf8).write(to: input)
    try Data(childText.utf8).write(to: child)
    try Data(#"\input{chapters/嵌套/part.tex}"#.utf8).write(to: root.appendingPathComponent("chapters/intro.tex"))
    try Data("unchanged".utf8).write(to: root.appendingPathComponent("chapters/嵌套/neighbor.tex"))
    try overlayFixturePNG(width: 1024, red: 1).write(to: picture)
    try overlayFixturePNG(width: 4, red: 0).write(to: root.appendingPathComponent("figures/small.png"))
    guard let tex = TeXEngine.executable else { throw UserIssue("测试需要 Tectonic") }
    let factory = { (index: Int) throws -> URL in
        let source = base.appendingPathComponent("stage-\(index)")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        for entry in ["chapters", "figures"] {
            try fm.createSymbolicLink(at: source.appendingPathComponent(entry),
                                      withDestinationURL: root.appendingPathComponent(entry))
        }
        let staged = source.appendingPathComponent("main.tex")
        try Data(("% temporary\n" + mainText).utf8).write(to: staged)
        return staged
    }
    let a = try factory(1)
    let count = try await ImageOverlay.prepare(main: input, staged: a, binary: tex, cache: cache)
    try check(count == 1, "同一张大图多处引用只处理一次")
    let first = try inspectOverlay(a, childText: childText)
    try check(try Workspace.read(input) == mainText, "原始主文件保持不变")
    try check(try Workspace.read(child) == childText, "多重目录软链接绝不能写回原文件")
    let result = try await TeXEngine.compile(main: a)
    try check(PDFDocument(data: result.pdf)?.pageCount == 1, "影子项目可直接编译")

    let b = try factory(2)
    _ = try await ImageOverlay.prepare(main: input, staged: b, binary: tex, cache: cache)
    try check(try inspectOverlay(b, childText: childText) == first, "重复构建复用同一图片 PDF")
    try overlayFixturePNG(width: 1024, red: 0.05).write(to: picture)
    let c = try factory(3)
    _ = try await ImageOverlay.prepare(main: input, staged: c, binary: tex, cache: cache)
    try check(try inspectOverlay(c, childText: childText) != first, "同路径替换图片后缓存必须更新")
    let d = try factory(4)
    let fakeCache = base.appendingPathComponent("bad-cache")
    try Data().write(to: fakeCache)
    let skipped = try await ImageOverlay.prepare(main: input, staged: d, binary: tex, cache: fakeCache)
    try check(skipped == 0, "缓存不可用时用原图")
    try check(try Workspace.read(d).hasSuffix(mainText), "失败时保留临时副本")
    try check(try Workspace.read(child) == childText, "不能改动原文件")
    try await protectOverlaySources(input, stage: factory(5), cache: cache, binary: tex)
    try await protectUnexpectedFolder(input, stage: factory(6), cache: cache, binary: tex)
    let finalStage = try factory(7)
    try await protectRootAlias(input, stage: finalStage, cache: cache, binary: tex)
    let task = Task {
        while !Task.isCancelled { await Task.yield() }
        return try await ImageOverlay.prepare(main: input, staged: finalStage, binary: tex, cache: cache)
    }
    task.cancel()
    do {
        _ = try await task.value
        try check(false, "取消后不得再改写临时源文件")
    } catch is CancellationError {}
}

private func inspectOverlay(_ stage: URL, childText: String) throws -> URL {
    let root = stage.deletingLastPathComponent()
    let main = try Workspace.read(stage)
    let child = try Workspace.read(root.appendingPathComponent("chapters/嵌套/part.tex"))
    let neighbor = try String(contentsOf: root.appendingPathComponent("chapters/嵌套/neighbor.tex"), encoding: .utf8)
    try check(neighbor == "unchanged", "保留子目录中未优化的兄弟文件")
    try check(main.hasPrefix("% temporary"), "保留入口先前的临时修改")
    let refs = FigureEdit.referencedPaths(in: child)
    try check(refs.count == 2 && refs[0].hasSuffix(".pdf") && refs[1] == "figures/small.png", "只处理大图")
    try check(FigureEdit.referencedPaths(in: main).first == refs[0], "主文件与嵌套章节同步替换")
    let expected = childText.replacingOccurrences(of: "]{figures/photos.png}", with: "]{\(refs[0])}")
    try check(child == expected, "注释、原选项与行号不变")
    let file = root.appendingPathComponent(refs[0]).resolvingSymlinksInPath()
    try check(PDFDocument(url: file)?.pageCount == 1, "引用的临时 PDF 必须可读")
    return file
}

private func protectOverlaySources(_ input: URL, stage: URL, cache: URL, binary: URL) async throws {
    let text = #"""
    \includegraphics{../author/figures/photos.png}
    \includegraphics[trim=0 0 10 15,clip]{figures/photos.png}
    \includegraphics{\imgfolder/photos.png}
    \input{../author/main.tex}
    \input{main}
    """#
    try Data(text.utf8).write(to: stage)
    let n = try await ImageOverlay.prepare(main: input, staged: stage, binary: binary, cache: cache)
    try check(n == 0, "跳过不明确的路径、特殊图像命令及父目录")
    try check(try Workspace.read(stage) == text, "无法确认等效时不改写")
    let unsafe = stage.deletingLastPathComponent().appendingPathComponent("unsafe.tex")
    try FileManager.default.createSymbolicLink(at: unsafe, withDestinationURL: input)
    let original = try Workspace.read(input)
    _ = try? await ImageOverlay.prepare(main: input, staged: unsafe, binary: binary, cache: cache)
    try check(try Workspace.read(input) == original, "入口意外为软链接时不可写入真实目录")
}

private func protectUnexpectedFolder(_ input: URL, stage: URL, cache: URL, binary: URL) async throws {
    let directory = stage.deletingLastPathComponent()
    let fm = FileManager.default
    let branch = directory.appendingPathComponent("chapters")
    let outside = directory.deletingLastPathComponent().appendingPathComponent("other")
    try fm.createDirectory(at: outside, withIntermediateDirectories: false)
    try fm.removeItem(at: branch)
    try fm.createSymbolicLink(at: branch, withDestinationURL: outside)
    do {
        _ = try await ImageOverlay.prepare(main: input, staged: stage, binary: binary, cache: cache)
        try check(false, "禁止脱离预期源目录的异常链接")
    } catch is UserIssue {}
    try check(try fm.contentsOfDirectory(atPath: outside.path).isEmpty, "不能向链接外部写入内容")
}

private func protectRootAlias(_ input: URL, stage: URL, cache: URL, binary: URL) async throws {
    let fm = FileManager.default
    let directory = stage.deletingLastPathComponent()
    let stagedAsLink = directory.deletingLastPathComponent().appendingPathComponent("stage-link")
    try fm.createSymbolicLink(at: stagedAsLink, withDestinationURL: directory)
    let linkInput = stagedAsLink.appendingPathComponent("main.tex")
    let bytes = try Data(contentsOf: stage)
    let processed = try await ImageOverlay.prepare(main: input, staged: linkInput, binary: binary, cache: cache)
    try check(processed == 0, "临时根目录不能是链接")
    try check(try Data(contentsOf: stage) == bytes, "禁止经由目录软链接写盘")
}

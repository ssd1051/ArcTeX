import CoreGraphics
import Foundation
import ImageIO

private func nativeBitmap(_ type: String) throws -> Data {
    let data = NSMutableData()
    guard let canvas = CGContext(data: nil, width: 20, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let output = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else {
        throw CheckFailure(message: "无法创建插图样本")
    }
    canvas.fill(CGRect(x: 0, y: 0, width: 20, height: 12))
    guard let image = canvas.makeImage() else { throw CheckFailure(message: "无法绘制插图样本") }
    CGImageDestinationAddImage(output, image, nil)
    try check(CGImageDestinationFinalize(output), "插图样本编码")
    return data as Data
}

private func nativeResult(_ source: String, path: String) throws -> String {
    let patch = try FigureEdit.planNative(in: source, selection: NSRange(location: 0, length: 0), path: path)
    return (source as NSString).replacingCharacters(in: patch.range, with: patch.replacement)
}

private func testNativeCommands() throws {
    let path = "图 片/结果 (a).JPEG"
    try check(try nativeResult("", path: path) == #"\includegraphics[width=\linewidth]{图 片/结果 (a).JPEG}"#,
              "中文及空格路径可手动插入")
    let src = #"\includegraphics*[page={5},width=.4\linewidth,trim={0 1 2 3},clip,page=4]{input.pdf} % old"#
    let expected = #"\includegraphics*[width=.4\linewidth,trim={0 1 2 3},clip]{图 片/结果 (a).JPEG} % old"#
    try check(try nativeResult(src, path: path) == expected, "位图替换时移除全部 page，保留其余参数和说明")
    try check(try nativeResult(#"\includegraphics[page=3]{input.pdf}"#, path: "a.png")
        == #"\includegraphics{a.png}"#, "无其余参数时清除空括号")
    try check(try nativeResult(#"\includegraphics[trim={a,b},page=5,clip]{input.pdf}"#, path: "a.jpg")
        == #"\includegraphics[trim={a,b},clip]{a.jpg}"#, "嵌套逗号不影响参数识别")
    try check(try nativeResult(#"\includegraphics[page=3]{input.pdf}"#, path: "a.pdf")
        == #"\includegraphics[page=1]{a.pdf}"#, "新 PDF 从第一页开始")
    try check(try nativeResult(#"\includegraphics[width=3cm]{old.jpg}"#, path: path)
        == #"\includegraphics[width=3cm]{图 片/结果 (a).JPEG}"#, "不改动已有宽度")
    for invalid in ["", "/tmp/x.pdf", "../x.jpg", ".hidden/x.jpg", "a//b.png", "x/../a.png", "a  b.jpg",
                    "x%z.pdf", #"x}\bad{z.pdf"#, "x#z.jpg", "draft.tex", "a.png\n"] {
        try expectFailure { _ = try nativeResult("", path: invalid) }
    }
    try expectFailure {
        _ = try FigureEdit.planNative(in: "% comment", selection: .init(location: 3, length: 0), path: "a.jpg")
    }
}

private func testNativeCopies(_ root: URL, _ jpg: Data, _ png: Data) throws {
    let fm = FileManager.default
    let child = root.appendingPathComponent("图 片")
    try fm.createDirectory(at: child, withIntermediateDirectories: false)
    let local = child.appendingPathComponent("试验 (图).JPG")
    try jpg.write(to: local)
    try check(try NativeFigure.importFile(local, into: root) == "图 片/试验 (图).JPG", "项目已有图片直接引用")
    try check(!fm.fileExists(atPath: root.appendingPathComponent("figures").path), "没有多余副本")
    let unsafe = child.appendingPathComponent("bad%{#}.png")
    try png.write(to: unsafe)
    let sanitized = try NativeFigure.importFile(unsafe, into: root)
    try check(sanitized.hasPrefix("figures/") && !sanitized.contains("%"), "特殊字符图片安全导入")
    try check(try Data(contentsOf: root.appendingPathComponent(sanitized)) == png, "复制不改变图片")
    try check(try Data(contentsOf: unsafe) == png, "保留原图片")
    let external = root.deletingLastPathComponent().appendingPathComponent("图 1.jpeg")
    try jpg.write(to: external)
    let first = try NativeFigure.importFile(external, into: root)
    try check(first.hasPrefix("figures/") && first.hasSuffix(".jpeg"), "外部图片复制到 figures")
    let existing = root.appendingPathComponent(first)
    try png.write(to: existing)
    let second = try NativeFigure.importFile(external, into: root)
    try check(first != second, "重名不覆盖")
    try check(try Data(contentsOf: existing) == png && Data(contentsOf: root.appendingPathComponent(second)) == jpg,
              "既有文件和新图片均完整")
    let pdf = URL(fileURLWithPath: "Resources/Example/figures/prism.pdf")
    let output = try NativeFigure.importFile(pdf, into: root)
    try check(try Data(contentsOf: pdf) == Data(contentsOf: root.appendingPathComponent(output)), "PDF 原样复制")
    try check(try NativeFigure.importFile(root.appendingPathComponent(output), into: root) == output, "复制后再次引用")
}

private func testNativeSafety(_ root: URL, _ png: Data) throws {
    let fm = FileManager.default
    let target = root.appendingPathComponent("test.png")
    try png.write(to: target)
    for (name, bytes) in [("not.jpg", png), ("bad.pdf", png), ("bad.png", Data("text".utf8)),
                          ("empty.png", Data()), ("image.tex", png)] {
        let file = root.appendingPathComponent(name)
        try bytes.write(to: file)
        try expectFailure { _ = try NativeFigure.importFile(file, into: root) }
    }
    let link = root.appendingPathComponent("link.png")
    try fm.createSymbolicLink(at: link, withDestinationURL: target)
    try expectFailure { _ = try NativeFigure.importFile(link, into: root) }
    let hard = root.appendingPathComponent("hard.png")
    try fm.linkItem(at: target, to: hard)
    try expectFailure { _ = try NativeFigure.importFile(hard, into: root) }
    try fm.removeItem(at: hard)
    let other = root.deletingLastPathComponent().appendingPathComponent("other")
    try fm.createDirectory(at: other, withIntermediateDirectories: false)
    let figures = other.appendingPathComponent("figures")
    try fm.createSymbolicLink(at: figures, withDestinationURL: root)
    try expectFailure { _ = try NativeFigure.importFile(target, into: other) }
    try expectFailure { _ = try NativeFigure.importFile(figures.appendingPathComponent("test.png"), into: root) }
    try expectFailure { _ = try NativeFigure.importFile(URL(string: "https://example.com/file.png")!, into: root) }
    try check(try Data(contentsOf: target) == png, "拒绝间接替换")
}

private func testNativePreparation(_ base: URL, _ png: Data) throws {
    let fm = FileManager.default
    let root = base.appendingPathComponent("prepared")
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    let outside = base.appendingPathComponent("snapshot.png")
    try png.write(to: outside)
    let prepared = try NativeFigure.prepare(outside, into: root)
    try check(try fm.contentsOfDirectory(atPath: root.path).isEmpty, "预检不可向项目写入")
    try Data("changed".utf8).write(to: outside)
    let saved = root.appendingPathComponent(try prepared.commit())
    try check(try Data(contentsOf: saved) == png, "确认时只使用已验证的原始数据")
    let replaced = try NativeFigure.prepare(saved, into: root)
    try png.write(to: saved, options: .atomic)
    try expectFailure { _ = try replaced.commit() }
    let modified = try NativeFigure.prepare(saved, into: root)
    try Data("edit".utf8).write(to: saved)
    try expectFailure { _ = try modified.commit() }
    try png.write(to: outside)
    let moved = try NativeFigure.prepare(outside, into: root)
    try fm.moveItem(at: root, to: base.appendingPathComponent("moved"))
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    try expectFailure { _ = try moved.commit() }
    try check(try fm.contentsOfDirectory(atPath: root.path).isEmpty, "不可向被替换的项目写入")
}

func runNativeFigureTests() throws {
    let fm = FileManager.default
    let base = Portable.temp.appendingPathComponent("Native-\(UUID())")
    let root = base.appendingPathComponent("论文")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let jpg = try nativeBitmap("public.jpeg")
    let png = try nativeBitmap("public.png")
    try testNativeCommands()
    try testNativePreparation(base, png)
    try testNativeCopies(root, jpg, png)
    try testNativeSafety(root, png)
}

#if NATIVE_FIGURE_STANDALONE
@main private enum NativeFigureRunner {
    static func main() {
        do {
            try runWorkspaceTests()
            try runFigureTests()
            try runNativeFigureTests()
            print("Workspace, native image and PPT figure tests passed")
        } catch {
            print(error)
            exit(1)
        }
    }
}
#endif

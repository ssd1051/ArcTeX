import Foundation
func expectFailure(_ action: () throws -> Void) throws {
    do { try action() } catch { return }
    throw CheckFailure(message: "预期操作失败")
}

func runWorkspaceTests() throws {
    let fm = FileManager.default
    let root = Portable.temp.resolvingSymlinksInPath().appendingPathComponent("Folio 测试 \(UUID())")
    defer { try? fm.removeItem(at: root) }
    let main = try Workspace.create(at: root)
    try check(main.lastPathComponent == "main.tex", "默认主文稿")
    try expectFailure { _ = try Workspace.create(at: root) }
    let chapter = try Workspace.newFile(named: "子文件.tex", in: root)
    let empty = try Workspace.read(chapter)
    try check(empty.isEmpty, "新建空文档")
    for name in ["../t.tex","文件.png","","part/1.tex",".hidden.tex","子文件.tex"] {
        try expectFailure { _ = try Workspace.newFile(named: name, in: root) }
    }
    let initial = "% note\n\\section{看见🌙}\n\\subsection*{成像}\n% \\section{ignore}"
    try Workspace.save(initial, to: chapter, baseline: empty)
    try check(try Workspace.read(chapter) == initial, "中文读写")
    try expectFailure { try Workspace.save("失效文本", to: chapter, baseline: empty) }
    let headings = Workspace.outline(initial)
    try check(headings.map(\.title) == ["看见🌙", "成像"], "解析大纲")
    try check((initial as NSString).substring(with: headings[1].range).contains("成像"), "UTF16 位置")
    try check(try Workspace.entry(for: root) == main, "打开文件夹")
    try check(try Workspace.entry(for: chapter) == main, "打开子文件")
    let nested = root.appendingPathComponent("parts")
    try fm.createDirectory(at: nested, withIntermediateDirectories: false)
    let sub = try Workspace.newFile(named: "deep.tex", in: nested)
    let link = root.appendingPathComponent("figures")
    try fm.createSymbolicLink(at: link, withDestinationURL: Portable.temp)
    try expectFailure { _ = try Workspace.writeFigure(Data(), in: root) }
    try fm.removeItem(at: link)
    let path = try Workspace.writeFigure(Data("pdf".utf8), in: root)
    try check(path.hasPrefix("figures/") && path.hasSuffix(".pdf"), "图文件命名")
    let entries = try Workspace.tree(root)
    try check(entries.map(\.url).contains(sub) && entries.contains { $0.depth == 1 && $0.url.pathExtension == "pdf" }, "项目文件树")
    try check(Workspace.location(in: initial, at: 7).0 == 2, "行定位")
    let solo = nested.appendingPathComponent("solo.tex")
    try Data(ArticleTemplate.starter.utf8).write(to: solo)
    try check(try Workspace.entry(for: nested) == solo, "自动选择主文件")
    try check(try Workspace.entry(for: solo) == solo, "独立主文稿")
    try check(try Workspace.entry(for: sub) == solo, "同目录入口")
    try expectFailure { _ = try Workspace.entry(for: link) }
    let invalid = root.appendingPathComponent("bad.tex")
    try Data([0xff, 0xfe, 0]).write(to: invalid)
    try expectFailure { _ = try Workspace.read(invalid) }
}

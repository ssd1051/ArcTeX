import Foundation

private func rejectLink(_ reason: String, _ work: () throws -> Void) throws {
    do { try work() } catch { return }
    throw CheckFailure(message: reason)
}

func runLinkStoreTests() throws {
    let fm = FileManager.default
    let base = Portable.temp.appendingPathComponent("Link Store 测试 \(UUID())")
    let root = base.appendingPathComponent("论文")
    let storage = base.appendingPathComponent("状态")
    let chapter = root.appendingPathComponent("章节/实验 1.tex")
    let other = base.appendingPathComponent("其他.tex")
    try fm.createDirectory(at: chapter.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    try Data().write(to: chapter)
    try Data().write(to: other)
    let rows = Data(#"[["edit","1","结果.pptx","/tmp/结果.pptx","3","4","282","1"]]"#.utf8)
    let window = try Slides.parse(rows)[0]
    let slide = try SlideLink(window: window)
    let store = LinkStore(root: root, storage: storage)
    let original = Data("first".utf8)
    let fresh = Data("second".utf8)
    let path = try Workspace.writeFigure(original, in: root)
    let pdf = root.appendingPathComponent(path)
    let link = try store.makeLink(path: path, source: chapter, slide: slide, data: original)
    try check(link.id == path && link.source == "章节/实验 1.tex", "存放相对路径")
    try check(!link.paused && link.checksum.count == 64, "默认启用与 SHA-256")
    try check(try store.load().isEmpty, "新项目没有历史链接")
    try check(!store.isReferenced(link), "未写入命令时跳过")
    let command = "\\includegraphics[width=.5\\linewidth]{\(path)}"
    try Data(("% " + command).utf8).write(to: chapter)
    try check(!store.isReferenced(link), "注释不算引用")
    try Data(command.utf8).write(to: chapter)
    try check(store.isReferenced(link), "有效引用")
    try store.save([link])
    try check(try LinkStore(root: root, storage: storage).load() == [link], "重新打开后能恢复")
    try check(try LinkStore(root: base, storage: storage).load().isEmpty, "同名文件按项目隔离")
    try rejectLink("不允许同一图片多个映射") { try store.save([link, link]) }
    let paused = link.pausing(true)
    try store.save([paused])
    try check(try store.load() == [paused] && paused.pausing(false) == link, "持久暂停")
    let updated = try store.update(link, data: fresh)
    try check(updated.checksum != link.checksum && updated.id == link.id, "保持引用地址")
    try check(try store.currentData(updated) == fresh, "原子写回内容")
    try rejectLink("滞后的指纹不能覆盖新数据") { _ = try store.update(link, data: original) }
    try Data("manual".utf8).write(to: pdf)
    try rejectLink("外部修改不能覆盖") { _ = try store.update(updated, data: original) }
    try check(try Data(contentsOf: pdf) == Data("manual".utf8), "保留手动修改")
    try rejectLink("禁止链接项目外文稿") {
        _ = try store.makeLink(path: path, source: other, slide: slide, data: original)
    }
    for bad in ["../slide-12345678-1.pdf", "/tmp/out.pdf", "figures/other.pdf", "figures/slide-../abc.pdf"] {
        try rejectLink("阻止非法目标 \(bad)") {
            _ = try store.makeLink(path: bad, source: chapter, slide: slide, data: original)
        }
    }
    try fm.removeItem(at: pdf)
    try fm.createSymbolicLink(at: pdf, withDestinationURL: other)
    try rejectLink("拒绝图片符号链接") { _ = try store.currentData(updated) }
    try fm.removeItem(at: pdf)
    let figures = root.appendingPathComponent("figures")
    try fm.removeItem(at: figures)
    try fm.createSymbolicLink(at: figures, withDestinationURL: base)
    try fresh.write(to: base.appendingPathComponent(pdf.lastPathComponent))
    try rejectLink("拒绝指向项目外的目录") { _ = try store.update(updated, data: original) }
    try fm.removeItem(at: chapter)
    try Data(command.utf8).write(to: other)
    try fm.createSymbolicLink(at: chapter, withDestinationURL: other)
    try check(!store.isReferenced(link), "禁止从源文件符号链接获取引用")
    try store.save([])
    try check(try store.load().isEmpty, "解除链接持久化")
    let metadata = try fm.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil)[0]
    try Data("broken".utf8).write(to: metadata)
    try rejectLink("损坏的元数据明确报错") { _ = try store.load() }
}

#if LINK_STORE_STANDALONE
@main struct LinkStoreTestApp {
    static func main() {
        do { try runLinkStoreTests(); print("Link store checks passed") }
        catch { print(error.localizedDescription); exit(1) }
    }
}
#endif

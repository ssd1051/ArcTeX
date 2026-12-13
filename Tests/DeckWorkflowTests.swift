import AppKit
import SwiftUI
import PDFKit

@MainActor
func runDeckWorkflowTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("ArcTeX Drop \(UUID())")
    try fm.copyItem(at: URL(fileURLWithPath: "Resources/Example"), to: root)
    defer { try? fm.removeItem(at: root) }
    let studio = Studio(remember: false)
    try studio.openMain(root.appendingPathComponent("main.tex"), live: false, editOnly: false)
    let host = NSHostingView(rootView: SourcePane(studio: studio))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 760),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    window.layoutIfNeeded()
    defer { studio.stop(); window.orderOut(nil) }
    let source = studio.text
    let spot = (source as NSString).range(of: "figures/prism.pdf").location
    let file = root.appendingPathComponent("Slides with spaces.pptx")
    let snap = try workflowDeck(file)
    studio.services.loadDeck = { _ in snap }
    studio.editor.onFileDrop?(file, spot)
    try check(studio.deckRequest != nil && studio.text == source, "拖入不立即改写代码")
    try await waitUntil { studio.deckSnapshot != nil }
    studio.cancelDeck()
    try check(studio.deckRequest == nil && studio.monitor.links.isEmpty, "取消不创建链接")
    studio.editor.onFileDrop?(file, spot)
    try await waitUntil { studio.deckSnapshot != nil }
    studio.confirmDeckPage(1)
    try await finishChoosingCrop(studio)
    try await waitUntil { studio.deckRequest == nil || studio.deckError != nil }
    guard let link = studio.monitor.links.first else { throw UserIssue(studio.deckError ?? "拖入未建立链接") }
    try check(link.slide == snap.slides[1] && link.path.hasPrefix("figures/"), "记录指定页和相对路径")
    try check(studio.editor.linkedFigurePaths == [link.path], "编辑器和侧栏共享链接")
    try check(studio.text == source.replacingOccurrences(of: "figures/prism.pdf", with: link.path), "只替换目标命令")
    try check(try Workspace.read(studio.file) == studio.text, "自动保存")
    let pdf = root.appendingPathComponent(link.path)
    try check(PDFDocument(url: pdf)?.page(at: 0)?.bounds(for: .mediaBox).width == 321, "只导出所选页")
    try check(studio.items.contains { $0.url == pdf }, "导入后展开 figures")
    try await testReopenAndRelink(studio, link: link, pdf: pdf)
    try await testOrdinaryFile(studio, root: root)
    try await testDeckCancellation(studio, file: file, snapshot: snap)
    try await testMoveToChapter(studio, snapshot: snap)
    try await testLinkIntegrity(studio, snapshot: snap)
}

private func workflowDeck(_ file: URL) throws -> DeckSnapshot {
    let entries = (1...2).map { page in
        ["edit", "1", file.lastPathComponent, file.path, String(page), "2", String(page + 500), "1"]
    }
    let slides = try Slides.parse(JSONEncoder().encode(entries)).map { try SlideLink(window: $0) }
    let data = NSMutableData()
    guard let sink = CGDataConsumer(data: data as CFMutableData),
          let pdf = CGContext(consumer: sink, mediaBox: nil, nil) else { throw UserIssue("测试文稿创建失败") }
    for width in [250, 321] {
        var box = CGRect(x: 0, y: 0, width: width, height: 120)
        pdf.beginPage(mediaBox: &box)
        pdf.setFillColor(gray: 0, alpha: 1)
        pdf.fill(box.insetBy(dx: 8, dy: 8))
        pdf.endPage()
    }
    pdf.closePDF()
    return DeckSnapshot(slides: slides, pdf: data as Data)
}

@MainActor
private func testReopenAndRelink(_ studio: Studio, link: FigureLink, pdf: URL) async throws {
    let monitor = studio.monitor
    let original = try Data(contentsOf: pdf)
    let oldText = studio.text
    monitor.toggle(link)
    studio.services.focusSlide = { _ in throw DeckBridgeError.missingFile }
    studio.editor.onEditFigure?(link.path)
    try await waitUntil { studio.openingFigure == nil }
    try check(studio.missingFigure?.link.slide == link.slide, "缺失的 PPT 提供重连")
    studio.missingFigure = nil
    try check(try Data(contentsOf: pdf) == original && monitor.links[0].paused, "取消保留图和暂停状态")
    let other = studio.root.appendingPathComponent("renamed.pptx")
    let snap = try workflowDeck(other)
    studio.services.loadDeck = { _ in snap }
    var opened = [SlideLink]()
    studio.services.focusSlide = { opened.append($0) }
    monitor.fetch = { links in
        try Dictionary(uniqueKeysWithValues: links.map { ($0, try Slides.extract(snap.pdf, page: $0.initialPage)) })
    }
    studio.beginDeck(other, destination: .relink(monitor.links[0]))
    try await waitUntil { studio.deckSnapshot != nil }
    studio.confirmDeckPage(0)
    try await finishChoosingCrop(studio)
    try await waitUntil { studio.deckRequest == nil && studio.openingFigure == nil && !monitor.syncing }
    let updated = monitor.links[0]
    try check(updated.slide == snap.slides[0] && !updated.paused && updated.path == link.path, "重连原地换页并恢复同步")
    try check(try Data(contentsOf: pdf) != original && studio.text == oldText, "重连不改引用")
    try check(opened == [updated.slide], "重连后打开指定页")
    monitor.toggle(updated)
    studio.editFigure(path: updated.path)
    try await waitUntil { studio.openingFigure == nil && !monitor.syncing }
    try check(opened.count == 2 && !monitor.links[0].paused, "侧栏打开自动恢复暂停的链接")
    let storage = studio.root.appendingPathComponent(".folio-test-links")
    try check(try LinkStore(root: studio.root, storage: storage).load() == monitor.links, "重启可用")
    try original.write(to: pdf)
    do {
        try monitor.relink(monitor.links[0], to: link.slide, bytes: original)
        throw CheckFailure(message: "不应接管外部修改")
    } catch is UserIssue { }
    try check(try Data(contentsOf: pdf) == original && monitor.links[0].slide == updated.slide, "外部编辑保护")
    monitor.remove(monitor.links[0])
    try check(studio.editor.linkedFigurePaths.isEmpty, "解绑移除 Edit")
}

@MainActor
private func testOrdinaryFile(_ studio: Studio, root: URL) async throws {
    let path = root.appendingPathComponent("figures/prism.pdf")
    let end = (studio.text as NSString).range(of: #"\end{document}"#).location
    studio.editor.onFileDrop?(path, end)
    try await waitUntil { !studio.importing }
    try check(studio.text.contains("figures/prism.pdf") && studio.monitor.links.isEmpty, "普通图片原生插入")
    try check(studio.editor.linkedFigurePaths.isEmpty, "普通图片不显示 PPT 入口")
    let saved = studio.text
    studio.handleFileDrop(path, offset: Int.max)
    try check(studio.text == saved, "拒绝过期拖放坐标")
    studio.problem = nil
}

@MainActor
private func testDeckCancellation(_ studio: Studio, file: URL, snapshot: DeckSnapshot) async throws {
    let before = studio.text
    studio.services.loadDeck = { _ in throw SlideFailure.permission }
    studio.handleFileDrop(file, offset: 0)
    try await waitUntil { studio.deckError != nil }
    try check(studio.deckSnapshot == nil && studio.text == before, "读取失败不更改文稿")
    studio.services.loadDeck = { _ in snapshot }
    studio.retryDeck()
    try await waitUntil { studio.deckSnapshot != nil }
    studio.confirmDeckPage(999)
    try check(studio.text == before && studio.deckRequest != nil, "未选择有效页时不插图")
    studio.cancelDeck()
    studio.services.loadDeck = { _ in
        try? await Task.sleep(for: .milliseconds(200))
        return snapshot
    }
    studio.handleFileDrop(file, offset: 0)
    studio.cancelDeck()
    try await Task.sleep(for: .milliseconds(250))
    try check(studio.text == before && studio.deckSnapshot == nil, "取消异步导入后结果失效")
}

@MainActor
private func testLinkIntegrity(_ studio: Studio, snapshot: DeckSnapshot) async throws {
    let monitor = studio.monitor
    let root = studio.root
    let source = studio.main
    let data = try Slides.extract(snapshot.pdf, page: 1)
    let storage = root.appendingPathComponent(".folio-test-links")
    let store = LinkStore(root: root, storage: storage)
    let paths = try [Workspace.writeFigure(data, in: root), Workspace.writeFigure(data, in: root)]
    let contents = paths.map { "\\includegraphics{\($0)}" }.joined(separator: "\n")
    try Data((studio.text + contents).utf8).write(to: source)
    let links = try zip(paths, snapshot.slides).map {
        try store.makeLink(path: $0, source: source, slide: $1, data: data)
    }
    try store.save(links)
    try studio.openMain(source, live: false)
    monitor.fetch = { _ in [links[0].slide: data] }
    try monitor.resumeEditing(monitor.links[0])
    try await waitUntil { !monitor.syncing }
    try check(monitor.links[1].paused, "仅恢复点选的链接")
    try check(try store.load() == links, "仅编辑模式的临时暂停不应写入其他链接")
    let record = try FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil)[0]
    let broken = Data("damaged".utf8)
    try broken.write(to: record)
    try studio.openMain(source, live: false)
    try await waitUntil { studio.editor.textView?.string == studio.text }
    let before = studio.text
    do {
        try studio.insertFigure(data, at: studio.target, link: links[0].slide)
        throw CheckFailure(message: "元数据失效时不能覆盖现有链接")
    } catch is UserIssue { }
    try check(try Data(contentsOf: record) == broken && before == studio.text, "损坏记录及源文件均未改写")
}

@MainActor
private func testMoveToChapter(_ studio: Studio, snapshot: DeckSnapshot) async throws {
    let data = try Slides.extract(snapshot.pdf, page: 2)
    let main = studio.main
    let path = try Workspace.writeFigure(data, in: studio.root)
    let command = "\\includegraphics{\(path)}"
    let chapter = studio.root.appendingPathComponent("chapter.tex")
    let source = try Workspace.read(main)
    try Data((source + command).utf8).write(to: main)
    try studio.monitor.add(path: path, slide: snapshot.slides[1], bytes: data, replacing: nil)
    try Data(source.utf8).write(to: main)
    try Data(command.utf8).write(to: chapter)
    try studio.select(chapter)
    studio.services.focusSlide = { _ in }
    studio.monitor.fetch = { _ in [snapshot.slides[1]: data] }
    studio.editFigure(path: path)
    try await waitUntil { studio.openingFigure == nil && !studio.monitor.syncing }
    try check(studio.monitor.links.first?.source == "chapter.tex", "原图引用已剪切到章节后 Edit 跟随当前文稿")
    try check(studio.monitor.problems.isEmpty && studio.text == command, "跟随新位置且不改代码")
    try studio.select(main)
}

import AppKit
import PDFKit
import SwiftUI

@MainActor
func runStudioTests() async throws {
    let root = Portable.temp.appendingPathComponent("Folio-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let example = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Example")
    try FileManager.default.copyItem(at: example, to: root)
    let studio = Studio(remember: false)
    try studio.open(root)
    try check(studio.file == studio.main && studio.items.count >= 3, "示例文稿")
    let host = NSHostingView(rootView: StudioView(studio: studio))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1340, height: 840),
                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.contentView = host
    window.layoutIfNeeded()
    try await waitUntil { studio.pdf != nil || studio.buildError }
    try check(try Data(contentsOf: root.appendingPathComponent("main.pdf")) == studio.data, "成功编译应自动保存预览")
    try check(studio.pdf?.pageCount == 1, "示例应有一页 \(studio.log)")
    try check(studio.usedFastBuild, "默认应使用快速编译")
    studio.compile(full: true)
    try await waitUntil { !studio.compiling }
    try check(!studio.usedFastBuild && !studio.buildError, "完整编译绕开缓存")
    try await Task.sleep(for: .milliseconds(400))
    try capture(host, as: "studio")
    try checkVisibleSource(host)
    let editor = studio.editor
    guard let view = editor.textView else { throw UserIssue("未创建编辑栏") }
    let title = (studio.text as NSString).range(of: "The Geometry of Light")
    editor.reveal(title)
    let target = studio.target
    try studio.apply("Prismatic Light", at: target)
    try check(studio.text.contains("Prismatic Light"), "AI 建议应用")
    try expectFailure { try studio.apply("stale", at: target) }
    try await waitUntil { studio.pdf?.string?.contains("Prismatic") == true }
    try check(try Workspace.read(studio.file) == studio.text, "自动保存")
    studio.toggleAI()
    try await Task.sleep(for: .milliseconds(400))
    try capture(host, as: "assistant")
    studio.toggleAI()
    let match = (studio.text as NSString).range(of: "figures/prism.pdf")
    editor.reveal(match)
    let figure = try Data(contentsOf: root.appendingPathComponent("figures/prism.pdf"))
    try studio.insertFigure(figure, at: studio.target)
    try check(studio.text.contains("figures/slide-"), "替换插图")
    view.undoManager?.undo()
    try check(studio.text.contains("figures/prism.pdf"), "撤销替换")
    let chapter = try Workspace.newFile(named: "intro.tex", in: root)
    try studio.select(chapter)
    try await Task.sleep(for: .milliseconds(200))
    editor.replace(.init(location: 0, length: 0), with: "New chapter")
    try studio.select(studio.main)
    try check(try Workspace.read(chapter) == "New chapter", "文件切换应先保存")
    try await Task.sleep(for: .milliseconds(200))
    try await waitUntil { !studio.previewStale && !studio.compiling }
    let oldPDF = studio.pdf
    editor.replace(.init(location: 0, length: 0), with: "\\unknowncommand\n")
    try await waitUntil { studio.buildError }
    try check(try Data(contentsOf: root.appendingPathComponent("main.pdf")) == studio.data, "编译失败不会清除已保存的预览 PDF")
    try check(studio.pdf === oldPDF, "保留上次成功预览")
    view.undoManager?.undo()
    try await waitUntil { !studio.buildError && studio.pdf != nil && !studio.compiling }
    try check(!studio.text.contains("unknowncommand"), "修正编译错误")
    let marker = (studio.text as NSString).range(of: "Prismatic Light")
    editor.replace(marker, with: "Quick Switch")
    studio.slideQuerying = true
    studio.slideTarget = studio.target
    studio.prompt = "Test private prompt"
    try studio.select(chapter)
    try check(studio.prompt.isEmpty && !studio.slideQuerying && studio.slideTarget == nil, "换文稿须结束旧任务")
    try await waitUntil { studio.pdf?.string?.contains("Quick Switch") == true }
    try check(!studio.previewStale, "切换文件前修改仍须重编")
    try studio.openMain(studio.main, live: false)
    try check(!studio.autoCompile && !studio.compiling && studio.pdf == nil, "仅编辑模式")
    try await Task.sleep(for: .milliseconds(140))
    let folder = studio.items.first(where: { $0.folder })!
    studio.show(folder)
    try check(studio.items.contains { $0.depth > 0 }, "展开文件夹")
    studio.show(folder)
    studio.sidebar()
    studio.togglePreview()
    try check(!studio.showSidebar && !studio.showPDF, "专注布局")
    studio.sidebar()
    studio.togglePreview()
    editor.replace(.init(location: 0, length: 0), with: "% Test\n")
    try await waitUntil { !studio.dirty }
    try check(studio.previewStale && !studio.compiling, "仅编辑模式保存仍保留过期提示")
    try Data("changed externally".utf8).write(to: studio.file)
    studio.edit("local draft")
    try expectFailure { try studio.flush() }
    try check(studio.dirty && studio.saveError != nil, "外部改动冲突时应保留用户内容")
    try studio.reload()
    try check(studio.text == "changed externally" && !studio.dirty, "明确重载外部内容")
    studio.stop()
    window.orderOut(nil)
}

@MainActor func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<300 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    throw UserIssue("等待应用状态变更超时")
}

@MainActor func capture(_ view: NSView, as name: String) throws {
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw UserIssue("截图失败") }
    view.cacheDisplay(in: view.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "Build/\(name).png"))
}

@MainActor private func checkVisibleSource(_ host: NSView) throws {
    let sample = NSRect(x: 258, y: 220, width: 360, height: 300)
    guard let rep = host.bitmapImageRepForCachingDisplay(in: sample) else { throw UserIssue("无法截图") }
    host.cacheDisplay(in: sample, to: rep)
    var ink = 0
    var paper = 0
    for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if color.greenComponent < 0.59 { ink += 1 }
            if color.greenComponent > 0.75 { paper += 1 }
        }
    }
    try check(ink > 40 && paper > 40, "源码文字必须在窗口中可见，深/浅像素 \(ink) / \(paper)")
}

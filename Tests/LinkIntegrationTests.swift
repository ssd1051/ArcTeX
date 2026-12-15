import SwiftUI
import PDFKit

@MainActor
func runLinkIntegrationTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Live Test \(UUID())")
    let example = URL(fileURLWithPath: "Resources/Example")
    try fm.copyItem(at: example, to: root)
    defer { try? fm.removeItem(at: root) }
    let deckURL = root.appendingPathComponent("Slides.pptx")
    try Data().write(to: deckURL)
    let records = [["edit","1","Slides.pptx",deckURL.path,"2","3","252","123"]]
    let windowInfo = try Slides.parse(JSONEncoder().encode(records))[0]
    let initial = try Data(contentsOf: root.appendingPathComponent("figures/prism.pdf"))
    let studio = Studio(remember: false)
    let monitor = studio.monitor
    studio.services.slides = { [windowInfo] }
    studio.services.export = { _ in initial }
    try studio.open(root)
    let host = NSHostingView(rootView: StudioView(studio: studio))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    window.layoutIfNeeded()
    try await waitUntil { studio.pdf != nil }
    let caret = NSRange(location: (studio.text as NSString).range(of: "prism.pdf").location, length: 0)
    studio.editor.reveal(caret)
    studio.chooseSlide(quick: false, linking: true)
    try await waitUntil { !studio.slideQuerying }
    try check(studio.linkSelection == 0 && studio.linkImages.count == 1, "按光标预选图片")
    studio.selectLinkImage(0)
    try check(studio.selection == caret, "取消链接流程不能破坏原光标或选区")
    studio.importSlide(windowInfo)
    try await finishChoosingCrop(studio)
    try await waitUntil { !studio.importing && !studio.previewStale && !studio.compiling }
    guard let link = monitor.links.first else { throw UserIssue(studio.problem ?? "未生成图链接") }
    let source = studio.text
    try check(source.contains(link.path) && link.slide.slideID == 252, "按稳定 ID 绑定")
    try check(source.contains(#"\caption{A prism separates light by wavelength.}"#), "保留图注")
    let panel = NSHostingView(rootView: LinkManager(studio:studio, monitor:monitor))
    panel.layoutSubtreeIfNeeded()
    try check(panel.fittingSize.height > 40, "管理器在有链接时正常显示")
    let ref = studio.pdf
    monitor.fetch = { _ in [link.slide: initial] }
    try await sync(monitor)
    try check(studio.pdf === ref && !studio.compiling && monitor.lastSync != nil, "无变化不重编")
    monitor.saveDeck = { _ in throw UserIssue("只读文稿") }
    monitor.setSavePresentations(true)
    try await sync(monitor)
    try check(monitor.problems[link.path]?.contains("Autosave failed") == true, "关联文稿保存失败须提示")
    monitor.setSavePresentations(false)
    try await sync(monitor)
    try check(monitor.problems.isEmpty, "停用保存不影响正常导出")
    let sequence = SyncSequence()
    monitor.setSavePresentations(true)
    monitor.fetch = { _ in try await sequence.readPage(link.slide, data: initial) }
    monitor.saveDeck = { _ in await sequence.saved() }
    try await sync(monitor)
    try check(await sequence.operations == ["read", "read", "save"] && monitor.problems.isEmpty,
              "PowerPoint 忙时需重试，取到预览后再保存")
    monitor.fetch = { _ in throw SlideFailure.invalidPage }
    try await sync(monitor)
    let finalOrder = await sequence.operations
    try check(finalOrder.last == "save" && finalOrder.count == 4,
              "导出失败仍需尝试保存")
    monitor.setSavePresentations(false)
    let next = try newVisual(width: 560)
    monitor.fetch = { request in
        try check(request.map(\.slideID) == [252], "使用固定 ID")
        return [link.slide: next]
    }
    monitor.setUpdatePolicy(.live)
    monitor.isPowerPointActive = { true }
    monitor.beginAutomaticUpdates()
    try await waitUntil { monitor.links.first?.checksum != link.checksum && !studio.compiling && !studio.previewStale }
    try check(try Data(contentsOf: root.appendingPathComponent(link.path)) == next, "原路径原子更新")
    try check(studio.pdf !== ref && !studio.buildError && studio.text == source, "换图自动重编且不改 LaTeX")
    try check(try Workspace.read(studio.file) == source, "正文无磁盘改写")
    try check(try Data(contentsOf: root.appendingPathComponent("figures/prism.pdf")) == initial, "原图片保持不变")
    try studio.openMain(studio.main, live: false, editOnly: false)
    try check(monitor.links.first?.paused == false && !studio.autoCompile, "手动编译不能自动暂停已授权的链接")
    try studio.openMain(studio.main, live: false)
    try check(monitor.links.first?.paused == true, "仅编辑模式不可自动改写外部图片")
    try studio.open(root)
    try check(monitor.links.first?.paused == false, "仅编辑模式暂停不改动原同步偏好")
    monitor.toggle(monitor.links[0])
    try studio.open(root)
    try check(monitor.links.first?.paused == true, "重开项目恢复暂停")
    monitor.fetch = { _ in throw SlideFailure.stale }
    monitor.refreshNow()
    try check(!monitor.syncing, "暂停后不自动写入")
    monitor.toggle(monitor.links[0])
    if !monitor.syncing { monitor.refreshNow() }
    try await waitUntil { !monitor.syncing }
    try check(monitor.problems[link.path] != nil, "PPT 不可用保留上一版")
    monitor.fetch = { _ in [:] }
    try await sync(monitor)
    try check(monitor.problems[link.path] != nil, "删除幻灯片不会改链")
    studio.locateLink(monitor.links[0])
    try check(studio.target.selected.contains(link.path), "可定位原图")
    monitor.fetch = { _ in
        try await Task.sleep(for: .milliseconds(100))
        return [link.slide: initial]
    }
    monitor.refreshNow()
    monitor.remove(monitor.links[0])
    try await Task.sleep(for: .milliseconds(260))
    try check(monitor.links.isEmpty && !monitor.syncing, "断开并取消进行中的导出")
    try check(try Data(contentsOf: root.appendingPathComponent(link.path)) == next, "断开保留 PDF")
    studio.stop()
    window.orderOut(nil)
}

@MainActor private func sync(_ monitor: LinkMonitor) async throws {
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
}

private func newVisual(width: CGFloat) throws -> Data {
    let output = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: width, height: 150)
    guard let stream = CGDataConsumer(data: output as CFMutableData),
          let context = CGContext(consumer: stream, mediaBox: &box, nil) else { throw UserIssue("无法生成测试图") }
    context.beginPDFPage(nil)
    context.setFillColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 1)
    context.fillEllipse(in: CGRect(x: 3, y: 8, width: 100, height: 100))
    context.endPDFPage()
    context.closePDF()
    return output as Data
}


private actor SyncSequence {
    private(set) var operations: [String] = []
    func readPage(_ slide: SlideLink, data: Data) throws -> [SlideLink: Data] {
        operations.append("read")
        if operations.count == 1 { throw LiveSlideFailure.closed }
        return [slide: data]
    }
    func saved() { operations.append("save") }
}

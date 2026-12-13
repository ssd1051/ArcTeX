import SwiftUI
import PDFKit

@MainActor
func finishChoosingCrop(_ studio: Studio, crop: SlideCrop = .full) async throws {
    try await waitUntil { studio.cropDraft != nil || studio.deckError != nil || studio.problem != nil }
    guard studio.cropDraft != nil else { throw UserIssue(studio.problem ?? studio.deckError ?? "裁切窗口没有出现") }
    studio.confirmCrop(crop)
    try await waitUntil { studio.deckRequest == nil || studio.deckError != nil }
    if let failure = studio.deckError { throw UserIssue(failure) }
}

@MainActor
func runCropWorkflowTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Crop-\(UUID())")
    try fm.copyItem(at: URL(fileURLWithPath:"Resources/Example"), to:root)
    defer { try? fm.removeItem(at:root) }
    let studio = Studio(remember: false)
    try studio.openMain(root.appendingPathComponent("main.tex"), live: false, editOnly: false)
    let host = NSHostingView(rootView: SourcePane(studio: studio))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 750), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    window.layoutIfNeeded()
    defer { window.orderOut(nil); studio.stop() }
    let input = [["edit", "1", "Mock.pptx", "/tmp/Mock.pptx", "1", "1", "807", "5"]]
    let info = try Slides.parse(JSONEncoder().encode(input))[0]
    let slide = try SlideLink(window: info)
    let raw = try workflowCropPage()
    let original = studio.text
    let index = (original as NSString).range(of: "figures/prism.pdf").location
    studio.services.loadDeck = { _ in DeckSnapshot(slides:[slide],pdf:raw) }
    let file = URL(fileURLWithPath:slide.deckPath)
    studio.handleFileDrop(file, offset:index)
    try await waitUntil { studio.deckSnapshot != nil }
    studio.confirmDeckPage(0)
    try await waitUntil { studio.cropDraft != nil }
    guard let draft = studio.cropDraft else { throw UserIssue("缺少裁切预览") }
    try check(draft.initial == draft.preview.suggested && draft.initial != .full, "首次自动去白边")
    try check(studio.text == original && studio.monitor.links.isEmpty, "确认前不修改正文")
    studio.cancelDeck()
    let figures = root.appendingPathComponent("figures")
    try check(try fm.contentsOfDirectory(atPath: figures.path) == ["prism.pdf"], "取消不输出半成品")
    studio.handleFileDrop(file, offset:index)
    try await waitUntil { studio.deckSnapshot != nil }
    studio.confirmDeckPage(0)
    let half = try SlideCrop(CGRect(x:0.1,y:0.25,width:0.5,height:0.5))
    try await finishChoosingCrop(studio, crop:half)
    guard let link = studio.monitor.links.first else { throw UserIssue("未建立链接") }
    try check(link.crop == half, "裁切跟随图片")
    let output = root.appendingPathComponent(link.path)
    try checkCropSize(output, 200, 100)
    try await verifyExistingCrop(studio, link: link, file: file, spot: index)
    try await verifyCroppedUpdates(studio, link: link, output: output, original: raw)
    try await verifyRecrop(studio, output: output, half: half)
    try await verifyStaleCrop(studio, slide: slide, file: file)
}

private func workflowCropPage(inside: Bool = false, outside: Bool = false) throws -> Data {
    let data = NSMutableData()
    var box = CGRect(x:0,y:0,width:400,height:200)
    guard let sink = CGDataConsumer(data:data as CFMutableData),
          let context = CGContext(consumer:sink, mediaBox:&box,nil) else { throw UserIssue("测试页创建失败") }
    context.beginPDFPage(nil)
    context.setFillColor(gray:0,alpha:1)
    context.fill(CGRect(x:inside ? 125 : 100,y:80,width:70,height:40))
    if outside { context.fill(CGRect(x:350,y:15,width:30,height:30)) }
    context.endPDFPage()
    context.closePDF()
    return data as Data
}

private func checkCropSize(_ url: URL, _ width: CGFloat, _ height: CGFloat) throws {
    let bounds = PDFDocument(url:url)?.page(at:0)?.bounds(for:.cropBox) ?? .zero
    try check(abs(bounds.width-width) < 0.1 && abs(bounds.height-height) < 0.1, "裁切尺寸 \(bounds)")
}

@MainActor private func verifyCroppedUpdates(_ studio: Studio, link: FigureLink, output: URL, original: Data) async throws {
    let monitor = studio.monitor
    let before = try Data(contentsOf:output)
    let source = studio.text
    let updated = try workflowCropPage(inside:true)
    monitor.fetch = { _ in [link.slide:updated] }
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
    let visible = try Data(contentsOf:output)
    try check(try PageFingerprint.digest(visible) != PageFingerprint.digest(before), "框内修改自动应用")
    try checkCropSize(output,200,100)
    try check(studio.deckRequest == nil && studio.cropDraft == nil && studio.text == source, "自动同步不弹窗不改源码")
    let more = try workflowCropPage(inside:true, outside:true)
    monitor.saveDeck = { _ in throw UserIssue("只读演示稿") }
    monitor.setSavePresentations(true)
    monitor.fetch = { _ in [link.slide:more] }
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
    try check(try Data(contentsOf:output) == visible, "框外修改不重写论文里的图片")
    let cached = SlideOriginals(root:studio.root, storage:studio.root.appendingPathComponent(".folio-test-originals"))
    try check(try cached.read(monitor.links[0]) == more, "缓存包含框外最新内容")
    try check(monitor.problems[link.path]?.contains("Autosave failed") == true, "写原稿失败不丢失未保存画面")
    monitor.setSavePresentations(false)
    let second = try Workspace.writeFigure(original,in:studio.root)
    let newText = source + "\n\\includegraphics{\(second)}"
    try Data(newText.utf8).write(to:studio.file)
    try studio.reload()
    try monitor.add(path:second,slide:link.slide,bytes:original,replacing:nil)
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
    try checkCropSize(output,200,100)
    try checkCropSize(studio.root.appendingPathComponent(second),400,200)
    try check(monitor.links[1].crop == nil, "同页不同图片裁切互相独立，旧链接默认整页")
    monitor.remove(monitor.links[1])
}

@MainActor private func verifyRecrop(_ studio: Studio, output: URL, half: SlideCrop) async throws {
    let monitor = studio.monitor
    monitor.toggle(monitor.links[0])
    try studio.openMain(studio.main, live:false, editOnly:false)
    let current = monitor.links[0]
    try check(current.crop == half && current.paused, "重启和暂停后仍有裁切记录")
    let source = studio.text
    let before = try Data(contentsOf: output)
    monitor.fetch = { _ in throw LiveSlideFailure.closed }
    studio.editor.onCropFigure?(current.path)
    try await waitUntil { studio.cropDraft != nil || studio.deckError != nil }
    try check(studio.cropDraft?.initial == half, "离线更改时从已保存的框开始")
    studio.cancelDeck()
    try check(try Data(contentsOf:output) == before && monitor.links[0] == current, "取消保留原图和范围")
    studio.cropFigure(path:current.path)
    try await finishChoosingCrop(studio)
    try checkCropSize(output,400,200)
    let restored = try Data(contentsOf:output)
    try check(try PageFingerprint.digest(restored) == PageFingerprint.digest(workflowCropPage(inside:true, outside:true)),
              "恢复整页包含刚同步的框外内容")
    try check(monitor.links[0].paused && monitor.links[0].crop == .full && studio.text == source,
              "调整裁切不恢复已暂停的链接，也不改原有路径")
    studio.cropFigure(path:current.path)
    try await waitUntil { studio.cropDraft != nil }
    let external = try workflowCropPage()
    try external.write(to:output)
    studio.confirmCrop(half)
    try await waitUntil { studio.deckError != nil || studio.deckRequest == nil }
    try check(try Data(contentsOf:output) == external && monitor.links[0].crop == .full, "保护手动修改的插图")
    studio.cancelDeck()
}

@MainActor private func verifyStaleCrop(_ studio: Studio, slide: SlideLink, file: URL) async throws {
    let raw = try workflowCropPage()
    studio.services.loadDeck = { _ in DeckSnapshot(slides:[slide],pdf:raw) }
    let spot = (studio.text as NSString).range(of: #"\end{document}"#).location
    studio.handleFileDrop(file,offset:spot)
    try await waitUntil { studio.deckSnapshot != nil }
    studio.confirmDeckPage(0)
    try await waitUntil { studio.cropDraft != nil }
    let initial = studio.text
    studio.confirmCrop(.full)
    studio.cancelDeck()
    try await Task.sleep(for:.milliseconds(150))
    try check(studio.text == initial && studio.monitor.links.count == 1, "异步取消丢弃过期确认结果")
}

@MainActor
private func verifyExistingCrop(_ studio: Studio, link: FigureLink, file: URL, spot: Int) async throws {
    let text = studio.text
    studio.handleFileDrop(file, offset: spot)
    try await waitUntil { studio.deckSnapshot != nil }
    studio.confirmDeckPage(0)
    try await waitUntil { studio.deckRequest == nil || studio.cropDraft != nil || studio.deckError != nil }
    try check(studio.deckRequest == nil && studio.text == text && studio.monitor.links.count == 1 &&
              studio.monitor.links[0].crop == link.crop, "同一张图重新导入同一页时直接使用原裁切")
    studio.handleFileDrop(file, offset: spot)
    try await waitUntil { studio.deckSnapshot != nil }
    let disk = try Workspace.read(studio.file)
    try Data((disk + "\n% external edit").utf8).write(to:studio.file)
    studio.confirmDeckPage(0)
    try await waitUntil { studio.deckError != nil || studio.deckRequest == nil }
    try check(studio.deckError != nil && studio.text == text, "导入期间外部改变源码应拒绝同页替换")
    studio.cancelDeck()
    try Data(disk.utf8).write(to:studio.file)
}

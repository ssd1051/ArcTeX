import AppKit
import Combine
import PDFKit
import SwiftUI

/// A repeatedly replaced figure leaves several saved bindings for one slide,
/// of which only the last is still present in the source.
@MainActor func runLinkStabilityTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Stability-\(UUID())", isDirectory: true)
    try fm.copyItem(at: URL(fileURLWithPath:"Resources/Example"), to:root)
    defer { try? fm.removeItem(at:root) }
    let main = root.appendingPathComponent("main.tex")
    let deck = root.appendingPathComponent("same.pptx")
    try Data([1,2]).write(to:deck)
    let slide = try SlideLink(deckPath:deck.path,slideID:255,title:"same.pptx",initialPage:1)
    let initial = try stabilityPage(inside:false, outside:false)
    let crop = try SlideCrop(CGRect(x:0.1,y:0.25,width:0.75,height:0.5))
    let image = try SlideCropEngine.apply(crop,to:initial)
    let store = LinkStore(root:root,storage:root.appendingPathComponent(".folio-test-links"))
    let links = try (0..<3).map { _ in
        let path = try Workspace.writeFigure(image,in:root)
        return try store.makeLink(path:path,source:main,slide:slide,data:image,crop:crop)
    }
    let source = try Workspace.read(main).replacingOccurrences(of:"figures/prism.pdf",with:links[2].path)
    try Data(source.utf8).write(to:main)
    try store.save(links)
    let studio = Studio(remember:false)
    let monitor = studio.monitor
    try studio.openMain(main,live:true)
    let host = NSHostingView(rootView:StudioView(studio:studio))
    let w = NSWindow(contentRect:NSRect(x:0,y:0,width:1280,height:780),styleMask:[.titled],backing:.buffered,defer:false)
    w.contentView = host
    w.layoutIfNeeded()
    defer { studio.stop(); w.orderOut(nil) }
    try await waitUntil { !studio.compiling && studio.preview.pdfView?.document === studio.pdf }
    guard let reader = studio.preview.pdfView, let pdf = studio.pdf else { throw UserIssue("未生成 PDF") }
    let revision = studio.revision
    let probe = StableDeck(slide:slide,page:initial)
    monitor.setUpdatePolicy(.live)
    monitor.activity = { probe.events }
    monitor.probe = { _ in probe.dirty }
    monitor.fetch = { try probe.export($0) }
    monitor.saveDeck = { _ in probe.saves += 1; probe.dirty = false }
    monitor.setSavePresentations(true)
    await monitor.checkChanges()
    let exports = probe.exports
    let before = monitor.lastSync
    let bytes = try store.currentData(links[2])
    let file = root.appendingPathComponent(links[2].path)
    let inode = try fm.attributesOfItem(atPath:file.path)[.systemFileNumber] as? NSNumber
    var notifications = 0, documents = 0, builds = 0
    let updates = monitor.objectWillChange.sink { notifications += 1 }
    let swaps = NotificationCenter.default.publisher(for:.PDFViewDocumentChanged,object:reader).sink { _ in documents += 1 }
    let requests = studio.$compiling.dropFirst().filter { $0 }.sink { _ in builds += 1 }
    defer { updates.cancel(); swaps.cancel(); requests.cancel() }
    for _ in 0..<5 {
        probe.events += 1
        await monitor.checkChanges()
    }
    try check(probe.exports == exports,"失效旧链接不能令干净的文稿重复导出，额外 \(probe.exports-exports) 次")
    try check(probe.saves == 0, "干净文稿不反复发保存请求")
    try monitor.resumeEditing(links[2])
    try await waitUntil { !monitor.syncing }
    try check(probe.exports == exports, "打开未变化的关联页不应重新导出")
    probe.page = try stabilityPage(inside:false,outside:true)
    for _ in 0..<3 {
        probe.events += 1
        probe.dirty = true
        await monitor.checkChanges()
    }
    try check(probe.saves == 3, "实际需要保存的其他内容仍应保存")
    try check(notifications == 0 && monitor.lastSync == before, "无可见变化时保持同步界面静默，通知 \(notifications)")
    try check(try store.currentData(links[2]) == bytes && fm.attributesOfItem(atPath:file.path)[.systemFileNumber] as? NSNumber == inode,
              "框外更新不应重写图片")
    try check(studio.revision == revision && studio.pdf === pdf && reader.document === pdf && builds == 0 && documents == 0,
              "无修改不重编、不重置预览")
    probe.page = try stabilityPage(inside:true,outside:true)
    probe.dirty = true
    probe.events += 1
    await monitor.checkChanges()
    try await waitUntil { !studio.compiling && reader.document === studio.pdf }
    try check(studio.pdf !== pdf && !studio.buildError && builds == 1 && documents == 1, "框内改动仅更新一次，编译 \(builds) 次，换页 \(documents) 次")
    probe.events += 1
    await monitor.checkChanges()
    try check(builds == 1 && documents == 1, "自动保存后不多刷新一次")
    let last = studio.pdf
    monitor.probe = { _ in throw LiveSlideFailure.closed }
    probe.events += 1
    await monitor.checkChanges()
    let count = notifications
    for _ in 0..<4 { probe.events += 1; await monitor.checkChanges() }
    try check(notifications == count && last === studio.pdf, "相同后台错误只发布一次")
    print("Stable preview: no idle writes or swaps, visible change builds \(builds), swaps \(documents)")
}

private final class StableDeck {
    var dirty = false
    var events = 1.0
    var exports = 0
    var saves = 0
    var page: Data
    let slide: SlideLink
    init(slide:SlideLink,page:Data) { self.slide=slide; self.page=page }
    func export(_ slides:[SlideLink]) throws -> [SlideLink:Data] {
        try check(slides == [slide],"同页只获取一次")
        exports += 1
        return [slide:page]
    }
}

private func stabilityPage(inside:Bool,outside:Bool) throws -> Data {
    let data = NSMutableData()
    var box = CGRect(x:0,y:0,width:480,height:200)
    guard let sink = CGDataConsumer(data:data as CFMutableData), let page = CGContext(consumer:sink,mediaBox:&box,nil)
    else { throw UserIssue("无法创建测试页") }
    page.beginPDFPage(nil)
    page.setFillColor(gray:0.1,alpha:1)
    page.fill(CGRect(x:inside ? 180 : 110,y:86,width:100,height:25))
    if outside { page.fill(CGRect(x:450,y:15,width:20,height:20)) }
    page.endPDFPage()
    page.closePDF()
    return data as Data
}

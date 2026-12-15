import AppKit
import Foundation
import PDFKit

@MainActor
func runForegroundSyncTests() async throws {
    let fm = FileManager.default
    let dir = Portable.temp.appendingPathComponent("Quiet-Office-\(UUID())",isDirectory:true)
    let main = try Workspace.create(at:dir)
    defer { try? fm.removeItem(at:dir) }
    let file = dir.appendingPathComponent("linked.pptx")
    try Data([0]).write(to:file)
    let slide = try SlideLink(deckPath:file.path,slideID:250,title:file.lastPathComponent,initialPage:1)
    let old = try Data(contentsOf:URL(fileURLWithPath:"Resources/Example/figures/prism.pdf"))
    let path = try Workspace.writeFigure(old,in:dir)
    let text = "\\includegraphics{\(path)}"
    try Data(text.utf8).write(to:main)
    let studio = Studio(remember:false)
    defer { studio.stop() }
    try studio.openMain(main,live:false,editOnly:false)
    let monitor = studio.monitor
    try check(monitor.updatePolicy == .live, "首次使用默认实时同步")
    let preferences = AppPreferences(file:dir.appendingPathComponent(".preferences.plist"))
    monitor.configure(for:studio, preferences:preferences)
    monitor.setUpdatePolicy(.manual)
    monitor.configure(for:studio, preferences:preferences)
    try check(monitor.updatePolicy == .manual, "重新打开保留用户的同步选择")
    var burst = SlideEditBurst()
    try check(burst.shouldWait(at:2.0, idle:0.05), "连续输入时短暂合并导出")
    try check(!burst.shouldWait(at:3.2, idle:0.1), "持续打字也有最长合并时间")
    try check(!burst.shouldWait(at:3.3, idle:0.8), "停笔后不增加等待")
    let office = QuietOffice(slide:slide)
    monitor.isPowerPointActive = { office.front }
    monitor.isEditorActive = { office.editor }
    monitor.activity = { office.actions }
    monitor.probe = { _ in
        office.reads += 1
        if office.version == 5, office.missed == 0 {
            office.missed += 1
            throw LiveSlideFailure.closed
        }
        return office.dirty
    }
    var temporarilyUnavailable = true
    monitor.saveDeck = { _ in
        if temporarilyUnavailable {
            temporarilyUnavailable = false
            throw LiveSlideFailure.closed
        }
        office.saves += 1
        office.dirty = false
        try Data([UInt8(office.saves)]).write(to:file)
    }
    monitor.fetch = { _ in
        office.exports += 1
        return [slide:try quietPage(office.version)]
    }
    try monitor.add(path:path,slide:slide,bytes:old,replacing:nil)
    monitor.setUpdatePolicy(.onReturn)
    monitor.setSavePresentations(true)
    try monitor.resumeEditing(monitor.links[0])
    try await waitUntil { !monitor.syncing }
    for i in 1...4 {
        office.mutate(i)
        await monitor.checkChanges()
    }
    try check(office.exports == 0 && office.saves == 4, "前台编辑只保存，不调用 PDF 导出")
    try check(try Data(contentsOf:dir.appendingPathComponent(path)) == old,"保留原图直到回到编辑器")
    let reads = office.reads
    for _ in 0..<5 { await monitor.checkChanges() }
    try check(office.reads == reads,"空闲时不轮询 Office")
    office.front = false
    await monitor.checkChanges()
    try check(office.exports == 0, "切到第三方应用时不导出")
    office.editor = true
    await monitor.checkChanges()
    try check(office.exports == 1 && office.saves == 4, "回到 ArcTeX 仅导出一次")
    let page = PDFDocument(url:dir.appendingPathComponent(path))?.page(at:0)
    try check(page?.bounds(for:.mediaBox).width == 404,"合并同步最后一次修改")
    await monitor.checkChanges()
    try check(office.exports == 1,"无修改不重复导出")
    monitor.setSavePresentations(false)
    office.front = true
    office.editor = false
    office.mutate(5)
    await monitor.checkChanges()
    try check(office.missed == 1 && monitor.problems.isEmpty, "导出后短暂无法读取文稿时继续探测")
    try check(office.exports == 1 && office.dirty,"未保存内容不会触发前台导出")
    office.front = false
    office.editor = true
    monitor.editorActivated()
    try await waitUntil { office.exports == 2 && !monitor.syncing }
    try check(office.dirty && office.saves == 4,"关闭自动保存仍可从内存刷新")
    office.front = true
    office.editor = false
    monitor.setUpdatePolicy(.live)
    office.mutate(6)
    await monitor.checkChanges()
    try check(office.exports == 3,"实时模式保留前台更新")
    monitor.setUpdatePolicy(.manual)
    office.mutate(7)
    await monitor.checkChanges()
    office.front = false
    office.editor = true
    await monitor.checkChanges()
    try check(office.exports == 3,"手动模式不自动导出")
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
    try check(office.exports == 4,"手动模式允许立即刷新")
    monitor.probe = { _ in
        monitor.refreshNow()
        monitor.refreshNow()
        return office.dirty
    }
    office.mutate(8)
    await monitor.checkChanges()
    try await waitUntil { !monitor.syncing }
    try check(office.exports == 5, "正在探测时连续点刷新只排队一次")
    monitor.setUpdatePolicy(.onReturn)
    office.mutate(9)
    monitor.probe = { _ in office.front = true; office.editor = false; return true }
    await monitor.checkChanges()
    try check(office.exports == 5,"探测期间回到 PPT 不导出")
    monitor.toggle(monitor.links[0])
    office.front = false
    office.editor = true
    await monitor.checkChanges()
    try check(office.exports == 5,"已暂停的图不执行暂存的刷新")
    try check(try Workspace.read(main) == text,"同步不改 LaTeX 路径")
    try await testDeferredAutosaveWarning(monitor)
}

@MainActor
private func testDeferredAutosaveWarning(_ monitor: LinkMonitor) async throws {
    monitor.setUpdatePolicy(.manual)
    monitor.setSavePresentations(true)
    monitor.toggle(monitor.links[0])
    let path = monitor.links[0].path
    monitor.probe = { _ in true }
    monitor.saveDeck = { _ in throw SlideFailure.permission }
    await monitor.checkChanges(input: 100)
    try check(monitor.problems[path]?.contains("Autosave failed") == true, "Show deferred save errors")
    let previous = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(previous) }
    InterfaceLanguage.activate(.chinese)
    try check(monitor.problems[path]?.contains("自动保存失败") == true, "Translate an existing save error")
    monitor.saveDeck = { _ in }
    await monitor.checkChanges(input: 101)
    try check(monitor.problems[path] == nil, "Clear a resolved warning after switching languages")
}

private final class QuietOffice {
    let slide: SlideLink
    var front = true
    var editor = false
    var actions = 0.0
    var dirty = false
    var version = 0
    var saves = 0
    var exports = 0
    var reads = 0
    var missed = 0
    init(slide:SlideLink) { self.slide=slide }
    func mutate(_ revision:Int) {
        actions += 1
        version = revision
        dirty = true
    }
}

private func quietPage(_ version: Int) throws -> Data {
    let out = NSMutableData()
    var box = CGRect(x:0,y:0,width:400+version,height:220)
    guard let sink = CGDataConsumer(data:out as CFMutableData),
          let page = CGContext(consumer:sink,mediaBox:&box,nil) else { throw UserIssue("无法创建测试页") }
    page.beginPDFPage(nil)
    page.fill(box.insetBy(dx:12,dy:12))
    page.endPDFPage()
    page.closePDF()
    return out as Data
}

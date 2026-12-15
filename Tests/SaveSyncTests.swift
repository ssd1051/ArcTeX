import Foundation
import PDFKit

@MainActor func runSaveSyncTests() async throws {
    try verifyCloudSaveTracking()
    let root = Portable.temp.appendingPathComponent("save-trigger-\(UUID())",isDirectory:true)
    let main = try Workspace.create(at:root)
    defer { try? FileManager.default.removeItem(at:root) }
    let file = root.appendingPathComponent("deck.pptx")
    let fixture = SavedFixture(file)
    try fixture.write(1)
    let monitorStudio = Studio(remember:false)
    defer { monitorStudio.stop() }
    try monitorStudio.openMain(main,live:false,editOnly:false)
    let monitor = monitorStudio.monitor
    let prefs = AppPreferences(file:root.appendingPathComponent(".app.plist"))
    monitor.configure(for:monitorStudio,preferences:prefs)
    monitor.setSavePresentations(true)
    monitor.probe = { _ in fixture.reads += 1;return fixture.dirty }
    monitor.fetch = { links in try fixture.pages(links) }
    monitor.saveDeck = { _ in fixture.saves += 1 }
    let initial = try fixture.pdf()
    let paths = try [Workspace.writeFigure(initial,in:root),Workspace.writeFigure(initial,in:root)]
    monitorStudio.edit(paths.map { "\\includegraphics{\($0)}" }.joined(separator:"\n"))
    try monitorStudio.flush()
    for (i,path) in paths.enumerated() {
        let link = try SlideLink(deckPath:file.path,slideID:256+i,title:"deck.pptx",initialPage:i+1)
        try monitor.add(path:path,slide:link,bytes:initial,replacing:nil)
    }
    monitor.setUpdatePolicy(.onSave)
    try check(!monitor.shouldSavePresentations && monitor.savePresentations, "保存同步临时关闭主动保存，保留偏好")
    try check(prefs.string(forKey:SlideUpdatePolicy.preference) == "onSave","保留保存模式")
    await monitor.checkChanges()
    try monitor.resumeEditing(monitor.links[0])
    try await waitUntil { !monitor.syncing }
    fixture.dirty = true
    for i in 0..<5 { await monitor.checkChanges(input:Double(i)) }
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
    fixture.dirty = false
    await monitor.checkChanges()
    try check(fixture.exports == 0 && fixture.saves == 0, "未保存、撤销、打开和点击检查不导出")
    try fixture.write(2)
    await monitor.checkChanges()
    try check(fixture.exports == 1 && fixture.slides == 2 && fixture.saves == 0,"一次保存，整份文稿只导出一次")
    let url = root.appendingPathComponent(paths[0])
    let saved = try Data(contentsOf:url)
    try check(saved != initial,"保存后更新")
    for _ in 0..<3 { await monitor.checkChanges() }
    try check(fixture.exports == 1,"空闲不重复")
    try fixture.write(3)
    fixture.dirty = true
    await monitor.checkChanges()
    try check(try fixture.exports == 1 && Data(contentsOf:url) == saved,"未保存的后续改动不写入")
    try fixture.write(4)
    fixture.dirty = false
    fixture.editDuringExport = true
    await monitor.checkChanges()
    try check(try fixture.exports == 2 && Data(contentsOf:url) == saved, "导出途中继续编辑不更新")
    fixture.dirty = false
    try fixture.write(5)
    fixture.saveDuringExport = true
    await monitor.checkChanges()
    try check(try Data(contentsOf:url) == saved,"导出期间再次保存丢弃旧帧")
    await monitor.checkChanges()
    let current = try Data(contentsOf:url)
    try check(current != saved && fixture.exports == 4 && fixture.saves == 0,"补上最新保存并保留自动保存设置")
    monitor.toggle(monitor.links[0])
    monitor.toggle(monitor.links[0])
    try await waitUntil { !monitor.syncing }
    await monitor.checkChanges()
    try check(fixture.exports == 4,"暂停恢复不伪造保存")
    monitor.setUpdatePolicy(.live)
    try check(monitor.shouldSavePresentations,"切回实时恢复原开关")
    monitor.setSavePresentations(false)
    monitor.setUpdatePolicy(.onSave)
    monitor.setUpdatePolicy(.live)
    try check(!monitor.shouldSavePresentations,"不改原先关闭的偏好")
}

private final class SavedFixture {
    let file:URL
    var dirty = false
    var reads = 0
    var revision = 0
    var exports = 0
    var saves = 0
    var slides = 0
    var editDuringExport = false
    var saveDuringExport = false
    init(_ file:URL) { self.file = file }
    func write(_ index:Int) throws {
        revision = index
        try Data(repeating:1,count:index).write(to:file,options:.atomic)
    }
    func pages(_ links:[SlideLink]) throws -> [SlideLink:Data] {
        exports += 1
        slides = links.count
        let data = try pdf()
        if editDuringExport { dirty = true; editDuringExport = false }
        if saveDuringExport { try write(revision + 1); saveDuringExport = false }
        return Dictionary(uniqueKeysWithValues: links.map {($0,data)})
    }
    func pdf() throws -> Data {
        let result = NSMutableData()
        var rect = CGRect(x:0,y:0,width:320+revision,height:120)
        guard let consumer = CGDataConsumer(data:result as CFMutableData),
              let pdf = CGContext(consumer:consumer,mediaBox:&rect,nil) else {throw UserIssue("测试 PDF 无法生成")}
        pdf.beginPDFPage(nil)
        pdf.fill(rect.insetBy(dx:10,dy:10))
        pdf.endPDFPage()
        pdf.closePDF()
        return result as Data
    }
}

@MainActor private func verifyCloudSaveTracking() throws {
    let gate = SavedSlideTracker()
    let key = "https://example.invalid/deck.pptx"
    let stamp = DeckStamp(key)
    let slide = try SlideLink(deckPath:key,slideID:421,title:"deck.pptx",initialPage:1)
    let link = FigureLink(path:"figures/sample.pdf",source:"main.tex",slide:slide,paused:false,checksum:"")
    gate.reconcile([link],enabled:true)
    try check(gate.needsCheck(key,stamp:stamp,explicit:false), "无本地路径时检查 PowerPoint 的保存状态")
    try check(!gate.ready(key,stamp:stamp,dirty:false), "打开已保存文稿不触发刷新")
    try check(!gate.ready(key,stamp:stamp,dirty:true), "云端未保存时等待")
    try check(gate.ready(key,stamp:stamp,dirty:false), "云端保存完成时刷新")
    gate.record(key,stamp:stamp,success:false)
    try check(!gate.needsCheck(key,stamp:stamp,explicit:false), "失败时不在每轮重试")
    try check(gate.needsCheck(key,stamp:stamp,explicit:true), "手动检查允许立即重试")
    gate.record(key,stamp:stamp,success:true)
    try check(!gate.ready(key,stamp:stamp,dirty:false), "一次保存只触发一次")
    gate.reconcile([link.pausing(true)],enabled:true)
    try check(!gate.needsCheck(key,stamp:stamp,explicit:true), "暂停后不再跟踪")
}

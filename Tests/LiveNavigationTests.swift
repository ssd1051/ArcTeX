import AppKit
import PDFKit
import SwiftUI

@MainActor func runLiveNavigationTests() async throws {
    let root = Portable.temp.appendingPathComponent("Folio Live \(UUID())")
    let folder = root.appendingPathComponent("chapters")
    let chapter = folder.appendingPathComponent("section.tex")
    let main = root.appendingPathComponent("main.tex")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let doc = #"""
    \documentclass{article}
    \begin{document}
    Top of document.
    \newpage
    \input{chapters/section}
    \end{document}
    """#
    let content = "First block of prose.\n\nA particular phrase about photometry.\n\nAn unrelated paragraph."
    try Data(doc.utf8).write(to: main)
    try Data(content.utf8).write(to: chapter)
    let studio = Studio(remember: false)
    defer { studio.stop() }
    try studio.open(root)
    let host = NSHostingView(rootView: StudioView(studio: studio))
    let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1230,height:780),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    window.layoutIfNeeded()
    try await waitUntil { !studio.compiling }
    guard let pdf = studio.pdf, let page = pdf.page(at:1),
          let sel = pdf.findString("photometry", withOptions: []).first else {
        throw UserIssue("测试文稿编译失败 \(studio.log)")
    }
    let original = studio.selection
    studio.preview.onDoubleClick?(1, CGPoint(x: 1, y: 1), "")
    try check(studio.file == studio.main && studio.selection == original, "双击空白不能选中或覆盖源码")
    let r = sel.bounds(for: page)
    try await Task.sleep(for: .milliseconds(180))
    guard let reader = studio.preview.pdfView as? PaperReader else { throw UserIssue("未显示预览") }
    reader.go(to:r, on:page)
    host.layoutSubtreeIfNeeded()
    let localPoint = reader.convert(CGPoint(x:r.midX, y:r.midY), from:page)
    let click = reader.convert(localPoint, to:nil)
    guard let event = NSEvent.mouseEvent(with:.leftMouseDown,location:click,modifierFlags:[],timestamp:0,
                                         windowNumber:window.windowNumber,context:nil,eventNumber:1,
                                         clickCount:2,pressure:1) else { throw UserIssue("无双击事件") }
    try check(reader.handleNavigationClick(event), "完整三栏编辑器中的 PDF 双击必须可命中")
    try await waitUntil { studio.file == chapter && studio.target.selected == "photometry" }
    try check(studio.file == chapter, "双击 PDF 跨文件定位到实际子文稿")
    studio.showPDF = false
    studio.editor.onDoubleClick?(3, "photometry")
    try await waitUntil { studio.showPDF && studio.preview.visiblePageIndex == 1 }
    try check(studio.preview.visiblePageIndex == 1, "双击源码恢复预览并跳到第二页")
    try await Task.sleep(for: .milliseconds(250))
    let selected = (studio.text as NSString).range(of:"photometry")
    let previous = studio.data
    let start = ProcessInfo.processInfo.systemUptime
    studio.editor.replace(selected, with:"radiometry")
    try await waitUntil { studio.localPreview != nil || studio.buildError }
    guard let local = studio.localPreview else { throw UserIssue("未出现局部预览") }
    try check(local.document.string?.contains("radiometry") == true, "只排版修改的段落")
    try check(local.document.string?.contains("unrelated") == false, "不能把相邻段落包含进局部预览")
    try check(previous == studio.data, "临时预览不得污染完整 PDF")
    print("  paragraph \(String(format: "%.3f",ProcessInfo.processInfo.systemUptime-start))s")
    try await waitUntil { !studio.previewStale && !studio.compiling }
    try check(studio.localPreview == nil && studio.pdf?.string?.contains("radiometry") == true, "整篇校正后替换局部稿")
    try check(try Data(contentsOf: root.appendingPathComponent("main.pdf")) == studio.data, "更新后保存整份 PDF")
    studio.autoCompile = false
    studio.edit(studio.text + "X")
    try await Task.sleep(for: .milliseconds(300))
    try check(studio.localPreview == nil, "手动模式不开局部编译")
    window.orderOut(nil)
}

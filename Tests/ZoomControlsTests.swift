import AppKit
import PDFKit
import SwiftUI

@MainActor
func runZoomControlsTests() async throws {
    let studio = Studio(remember: false)
    let frame = NSRect(x: 0, y: 0, width: 1000, height: 510)
    let window = ZoomWorkspaceWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.studio = studio
    let root = NSView(frame: frame)
    window.contentView = root
    let source = (0..<180).map { "Line \($0) with a few words" }.joined(separator: "\n")
    let selected = (source as NSString).range(of: "Line 82")
    let document = Portable.temp.appendingPathComponent("zoom.tex")
    func editor() -> SourceEditor {
        SourceEditor(text: .constant(source), selection: .constant(selected), file: document,
                     fontSize: studio.font, bridge: studio.editor)
    }
    let coordinator = editor().makeCoordinator()
    let scroll = coordinator.makeScroll()
    scroll.frame = CGRect(x: 0, y: 0, width: 440, height: 510)
    root.addSubview(scroll)
    let pdf = PDFDocument()
    for index in 0..<3 {
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 600, height: 780), for: .mediaBox)
        pdf.insert(page, at: index)
    }
    let reader = PaperPreview(document: pdf, bridge: studio.preview).makeReader()
    reader.frame = CGRect(x: 500, y: 0, width: 500, height: 510)
    root.addSubview(reader)
    root.layoutSubtreeIfNeeded()
    defer { coordinator.detach(); reader.detach(); window.orderOut(nil); studio.stop() }
    guard let view = studio.editor.textView as? EditorTextView else { throw UserIssue("无源码编辑器") }
    window.makeFirstResponder(view)
    view.scrollRangeToVisible(selected)
    scroll.layoutSubtreeIfNeeded()
    let y = view.visibleRect.minY
    let mark = view.characterIndexForInsertion(at: CGPoint(x: 18, y: y + 3))
    let initialY = (view.fragment(at: mark)?.minY ?? 0) - y
    try check(y > 0, "测试编辑器应已经滚动")
    let scale = reader.scaleFactor
    let plus = try zoomKey("=", window)
    try check(window.routeZoomKey(plus) && studio.font == 15, "⌘= 放大源码")
    coordinator.update(editor())
    scroll.layoutSubtreeIfNeeded()
    try check(view.selectedRange() == selected && view.string == source, "缩放不改源码和选区")
    let finalY = (view.fragment(at: mark)?.minY ?? 0) - view.visibleRect.minY
    try check(abs(initialY - finalY) < 3, "缩放应锁定首个可见行 \(initialY) \(finalY)")
    try check(reader.scaleFactor == scale, "左侧缩放不改变 PDF")
    try check(try window.routeZoomKey(zoomKey("+", window, flags: [.command, .shift])) && studio.font == 16,
              "兼容 Shift 加号")
    try check(try window.routeZoomKey(zoomKey("-", window)) && studio.font == 15, "⌘- 缩小源码")
    try check(try window.routeZoomKey(zoomKey("0", window)) && studio.font == 14, "⌘0 恢复默认字号")
    try check(try !window.routeZoomKey(zoomKey("=", window, flags: [])), "普通等号仍可输入")
    try check(try !window.routeZoomKey(zoomKey("0", window, flags: [.command, .option])), "其他组合键不被拦截")
    let point = scroll.convert(CGPoint(x: 180, y: 120), to: nil)
    try check(!window.routeZoomWheel(at: point, delta: 3, precise: false, flags: []), "普通滚动仍归源码编辑器")
    try check(!window.routeZoomWheel(at: CGPoint(x: 467, y: 120), delta: 1, precise: false, flags: .command),
              "分栏之外不缩放")
    try check(window.routeZoomWheel(at: point, delta: 1, precise: false, flags: .command) && studio.font == 15,
              "滚轮按鼠标所在区域缩放")
    for _ in 0..<12 { _ = window.routeZoomWheel(at: point, delta: 1, precise: true, flags: .command) }
    try check(studio.font > 15 && studio.font < 17, "合并触控板细微变化")
    try verifyWheelSafety(studio, window, point)
    try await zoomPreviewChecks(studio, window, reader)
    try verifyWideAssetZoom(studio,window,root)
    let field = NSTextField(frame: NSRect(x: 460, y: 15, width: 120, height: 24))
    root.addSubview(field)
    window.makeFirstResponder(field)
    try check(!window.routeZoomKey(plus), "文件名和其他输入框不劫持缩放键")
    studio.showAISettings = true
    try check(!window.routeZoomWheel(at: point, delta: 1, precise: false, flags: .command), "设置窗口不影响工作区")
    studio.showAISettings = false
    let other = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    try check(try !window.routeZoomKey(zoomKey("=", other)), "不响应其他窗口的事件")
    other.orderOut(nil)
}

@MainActor
private func zoomKey(_ key: String, _ window: NSWindow, flags: NSEvent.ModifierFlags = .command) throws -> NSEvent {
    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0) else {
        throw CheckFailure(message: "无法创建缩放键盘事件")
    }
    return event
}

@MainActor
private func zoomPreviewChecks(_ studio: Studio, _ window: ZoomWorkspaceWindow, _ reader: PaperReader) async throws {
    let area = CGPoint(x: reader.bounds.midX + 36, y: reader.bounds.midY + 28)
    let point = reader.convert(area, to: nil)
    let font = studio.font
    let initial = reader.scaleFactor
    window.noteZoomClick(at: point)
    try check(try window.routeZoomKey(zoomKey("+", window)), "点击 PDF 后使用快捷键")
    try check(reader.scaleFactor > initial && studio.font == font, "右侧独立缩放")
    studio.preview.zoom(1.45)
    studio.preview.step(1)
    reader.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(35))
    guard let page = reader.page(for: area, nearest: true) else { throw UserIssue("预览页无效") }
    let landmark = reader.convert(area, to: page)
    let before = reader.scaleFactor
    try check(window.routeZoomWheel(at: point, delta: 8, precise: true, flags: .command), "触控板缩放 PDF")
    let after = reader.convert(landmark, from: page)
    try check(reader.scaleFactor > before && reader.scaleFactor < before * 1.15, "触控板连续缩放")
    try check(abs(after.y - area.y) < 4 && abs(after.x - area.x) < 4, "指针下方的 PDF 位置应保持稳定")
    try check(try window.routeZoomKey(zoomKey("0", window)) && reader.autoScales, "PDF 恢复适宽")
    studio.showPDF = false
    try check(try window.routeZoomKey(zoomKey("-", window)) && studio.font < font, "隐藏预览后恢复编辑器缩放")
    studio.showPDF = true
}

@MainActor private func verifyWideAssetZoom(_ studio:Studio, _ window:ZoomWorkspaceWindow, _ host:NSView) throws {
    let document = PDFDocument()
    let page = PDFPage()
    page.setBounds(CGRect(x:0,y:0,width:4096,height:1380),for:.mediaBox)
    document.insert(page,at:0)
    let url = Portable.temp.appendingPathComponent("wide.png")
    let reader = PaperPreview(document:document,bridge:studio.assetBridge).makeReader()
    reader.frame = CGRect(x:500,y:0,width:330,height:480)
    host.addSubview(reader)
    defer { reader.detach(); reader.removeFromSuperview(); studio.assetPreview = nil }
    studio.preferZoom(.source)
    studio.assetPreview = AssetPreview(url:url,document:document,stamp:nil,error:nil)
    try check(window.keyboardArea == .source,"更新右侧插图不能改变用户选中的缩放区域")
    studio.visiblePreview.fit()
    let fit = reader.scaleFactor
    try check(fit * 4096 <= 331, "宽图适应窄分栏")
    studio.visiblePreview.zoom(1/1.15)
    try check(reader.scaleFactor < fit,"窄栏中的大图也能正常缩小")
}

@MainActor
private func verifyWheelSafety(_ studio: Studio, _ window: ZoomWorkspaceWindow, _ point: CGPoint) throws {
    let initial = studio.font
    try check(window.routeZoomWheel(at: point, delta: 64, precise: true, flags: .command, momentum: true),
              "Consume trailing momentum to avoid accidental scrolls")
    for delta in [CGFloat.nan, .infinity, -.infinity, 0] {
        try check(!window.routeZoomWheel(at: point, delta: delta, precise: true, flags: .command),
                  "Reject invalid or empty scroll events")
    }
    try check(studio.font == initial, "Invalid input and momentum must not change the font size")
    for _ in 0..<32 { studio.zoomSource(.larger) }
    try check(studio.font == 24, "Limit editor zoom at the maximum font size")
    for _ in 0..<32 { studio.zoomSource(.smaller) }
    try check(studio.font == 10, "Limit editor zoom at the minimum font size")
    studio.zoomSource(.reset)
    try check(studio.font == 14, "Reset editor font size independently")
}

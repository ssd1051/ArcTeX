import AppKit
import CoreText
import PDFKit
import SwiftUI

@MainActor
func runGestureTests() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 470), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let host = NSView(frame: NSRect(x: 0, y: 0, width: 920, height: 470))
    window.contentView = host
    try testTextDoubleClick(window, host)
    try testPDFDoubleClick(window, host)
    try testHostedDoubleClick(window)
    window.orderOut(nil)
}

@MainActor private func clickEvent(_ window: NSWindow, _ point: CGPoint, count: Int = 2,
                                   type: NSEvent.EventType = .leftMouseDown) throws -> NSEvent {
    guard let event = NSEvent.mouseEvent(with: type, location: point,
                                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                        clickCount: count, pressure: 1) else {
        throw CheckFailure(message: "无法创建离屏导航测试事件")
    }
    return event
}

@MainActor private func testTextDoubleClick(_ window: NSWindow, _ host: NSView) throws {
    let bridge = EditorBridge()
    let text = "第一行\n😺 native editor\nDouble Clickable text"
    var mark = NSRange(location: 0, length: 0)
    let source = SourceEditor(text: .constant(text),
                              selection: Binding(get: { mark }, set: { mark = $0 }),
                              file: URL(fileURLWithPath: "/tmp/sample.tex"), fontSize: 14, bridge: bridge)
    let coordinator = source.makeCoordinator()
    let scroll = coordinator.makeScroll()
    scroll.frame = CGRect(x: 0, y: 0, width: 423, height: 470)
    host.addSubview(scroll)
    host.layoutSubtreeIfNeeded()
    defer { coordinator.detach(); scroll.removeFromSuperview() }
    guard let view = bridge.textView as? EditorTextView, let manager = view.layoutManager,
          let container = view.textContainer else { throw CheckFailure(message: "编辑器初始化失败") }
    var selected: (Int, String)?
    bridge.onDoubleClick = { selected = ($0, $1) }
    let range = (text as NSString).range(of: "Clickable")
    let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
    let local = CGPoint(x: box.midX + view.textContainerOrigin.x, y: box.midY + view.textContainerOrigin.y)
    let point = view.convert(local, to: nil)
    window.makeFirstResponder(view)
    NSApp.postEvent(try clickEvent(window, point, type: .leftMouseUp), atStart: true)
    view.mouseDown(with: try clickEvent(window, point))
    try check(selected?.0 == 3 && selected?.1 == "Clickable", "源码双击提供行号和目标词。\(String(describing: selected))")
    try check(mark == range, "保留原生双击选词功能")
    try check(view.string == text, "跳转不改文稿")
}

private func navigationFixture() throws -> PDFDocument {
    let data = NSMutableData()
    var media = CGRect(x: 0, y: 0, width: 480, height: 680)
    guard let consumer = CGDataConsumer(data: data as CFMutableData),
          let context = CGContext(consumer: consumer, mediaBox: &media, nil) else {
        throw CheckFailure(message: "无法生成测试文稿")
    }
    for i in 0..<3 {
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: "Paper \(i) Navigation",
            attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 16, nil)])
        let line = CTLineCreateWithAttributedString(text)
        for x in [CGFloat(30), CGFloat(265)] {
            context.textPosition = CGPoint(x: x, y: 321)
            CTLineDraw(line, context)
        }
        context.endPDFPage()
    }
    context.closePDF()
    guard let doc = PDFDocument(data: data as Data) else { throw CheckFailure(message: "测试 PDF 无效") }
    return doc
}

@MainActor private func testPDFDoubleClick(_ window: NSWindow, _ host: NSView) throws {
    let doc = try navigationFixture()
    let bridge = PreviewBridge()
    let reader = PaperPreview(document: doc, bridge: bridge).makeReader()
    reader.frame = CGRect(x: 430, y: 0, width: 490, height: 470)
    host.addSubview(reader)
    defer { reader.detach(); reader.removeFromSuperview() }
    host.layoutSubtreeIfNeeded()
    guard let sheet = doc.page(at: 1), let source = sheet.string as NSString? else {
        throw CheckFailure(message: "需要两页 PDF")
    }
    let range = source.range(of: "Navigation", options: .backwards)
    guard let match = sheet.selection(for: range) else { throw CheckFailure(message: "PDF 中应有目标词") }
    let rect = match.bounds(for: sheet)
    let sync = CGRect(x: rect.minX, y: 680 - rect.maxY, width: rect.width, height: rect.height)
    var selected: (Int, CGPoint, String)?
    bridge.onDoubleClick = { selected = ($0, $1, $2) }
    bridge.zoom(1.45)
    bridge.reveal(page: 1, rect: sync.insetBy(dx: -24, dy: -1), word: "Navigation")
    host.layoutSubtreeIfNeeded()
    let pagePoint = CGPoint(x: rect.midX, y: rect.midY)
    let local = reader.convert(pagePoint, from: sheet)
    let point = reader.convert(local, to: nil)
    try check(bridge.visiblePageIndex == 1, "应跳至第二页")
    try check(reader.bounds.contains(local), "放大后目标必须在屏幕内。\(local)")
    try check(reader.highlightedSelections?.first?.string == "Navigation", "应只高亮目标词")
    let highlight = reader.highlightedSelections?.first?.bounds(for: sheet) ?? .zero
    try check(abs(highlight.midX - rect.midX) < 4, "双栏同词需定位到右栏")
    try check(!reader.handleNavigationClick(try clickEvent(window, point, count: 1)), "单击须保留给 PDFKit")
    try check(!reader.handleNavigationClick(try clickEvent(window, CGPoint(x: 20, y: 10))), "编辑栏单击不触发 PDF 跳转")
    try check(reader.handleNavigationClick(try clickEvent(window, point)), "识别 PDFKit 子视图上的双击")
    try check(selected?.0 == 1 && selected?.2 == "Navigation", "PDF 双击提供正确页和原词")
    let mapped = selected?.1 ?? .zero
    try check(abs(mapped.x - sync.midX) < 1 && abs(mapped.y - sync.midY) < 1, "PDF 坐标须按左上角转换")
    let zoom = reader.scaleFactor
    bridge.reveal(page: -1, rect: .zero, word: "")
    bridge.reveal(page: Int.max, rect: sync, word: "ignored")
    try check(bridge.visiblePageIndex == 1 && reader.scaleFactor == zoom, "无效页号无副作用")
    bridge.reveal(page: 2, rect: sync, word: "not-found")
    try check(bridge.visiblePageIndex == 2, "未匹配单词时仍跳到对应行")
    reader.replaceDocument(try navigationFixture())
    try check(reader.highlightedSelections?.isEmpty != false, "刷新 PDF 要清理旧高亮")
    reader.detach()
    try check(!reader.handleNavigationClick(try clickEvent(window, point)), "释放视图后不得触发回调")
}

@MainActor private func testHostedDoubleClick(_ window: NSWindow) throws {
    let bridge = PreviewBridge()
    let doc = try navigationFixture()
    let host = NSHostingView(rootView: VStack(spacing: 0) {
        PaperPreview(document: doc, bridge: bridge)
        Color.clear.frame(height: 130)
    })
    window.contentView = host
    window.layoutIfNeeded()
    host.layoutSubtreeIfNeeded()
    guard let reader = bridge.pdfView as? PaperReader, let page = doc.page(at: 0) else {
        throw CheckFailure(message: "SwiftUI 没有挂载 PDF 阅读器")
    }
    defer { reader.detach() }
    var received = 0
    bridge.onDoubleClick = { _, _, _ in received += 1 }
    let pageRect = CGRect(x: 20, y: 620, width: 120, height: 20)
    reader.go(to: pageRect, on: page)
    let local = reader.convert(CGPoint(x: pageRect.midX, y: pageRect.midY), from: page)
    let point = reader.convert(local, to: nil)
    let event = try clickEvent(window, point)
    try check(reader.handleNavigationClick(event), "SwiftUI 的翻转坐标下也应识别 PDF 子视图")
    NSApp.sendEvent(event)
    try check(received == 2, "AppKit 本地分发应在 PDFKit 处理双击前触发跳转")
    bridge.reveal(page: 0, rect: CGRect(x: 40, y: 20, width: 50, height: 10), word: "")
    try check(reader.spotlight != nil, "无文字的位置须高亮矩形")
    reader.dismissSpotlight()
    try check(reader.spotlight == nil, "临时高亮应可清理")
}

#if GESTURE_STANDALONE
@main struct GestureTestRunner {
    @MainActor static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        do { try runGestureTests(); print("Gesture tests passed") }
        catch { print(error.localizedDescription); exit(1) }
    }
}
#endif

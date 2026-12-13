import AppKit
import SwiftUI
import PDFKit
import CoreText

@MainActor
private func examplePDF(_ count: Int) -> PDFDocument {
    let doc = PDFDocument()
    for i in 0..<count {
        let page = PDFPage()
        page.setBounds(NSRect(x: 0, y: 0, width: 600, height: 800), for: .mediaBox)
        doc.insert(page, at: i)
    }
    return doc
}

@MainActor
func runPreviewTests() throws {
    _ = NSApplication.shared
    try testReadingAnchor()
    let bridge = PreviewBridge()
    let doc = examplePDF(4)
    let preview = PaperPreview(document: doc, bridge: bridge)
    let view = preview.makeReader()
    view.setFrameSize(NSSize(width: 480, height: 490))
    view.layoutSubtreeIfNeeded()
    view.synchronize()
    try check(view.document === doc && view.displayMode == .singlePageContinuous, "连续预览")
    try check(view.displayDirection == .vertical && view.pageShadowsEnabled, "垂直阅读与纸张阴影")
    try check(bridge.page == 1 && bridge.percent > 0, "初始页面和缩放")
    guard let sheet = doc.page(at: 0) else { throw CheckFailure(message: "PDF 页面缺失") }
    let pageRect = view.convert(sheet.bounds(for: .cropBox), from: sheet)
    try check((14...23).contains(pageRect.minX), "适宽边距 \(pageRect)")
    let initial = view.scaleFactor
    view.setFrameSize(NSSize(width: 580, height: 490))
    view.layoutSubtreeIfNeeded()
    try check(view.scaleFactor > initial, "调整宽度跟随窗口")
    bridge.zoom(1.25)
    let manual = view.scaleFactor
    try check(manual > initial * 1.3, "放大页面")
    bridge.zoom(-1)
    try check(manual == view.scaleFactor, "忽略无效缩放")
    bridge.step(1)
    view.synchronize()
    try check(bridge.page == 2, "下一页为 \(bridge.page)")
    bridge.step(800)
    view.synchronize()
    try check(bridge.page == 4, "限制最大页")
    bridge.step(-2)
    view.synchronize()
    try check(bridge.page == 2, "回到第二页")
    guard let second = doc.page(at: 1) else { throw CheckFailure(message: "缺少第二页") }
    view.go(to: PDFDestination(page: second, at: NSPoint(x: 54, y: 620)))
    let before = view.currentDestination?.point
    let refreshed = examplePDF(4)
    view.replaceDocument(refreshed)
    view.synchronize()
    try check(view.document === refreshed && bridge.page == 2, "刷新预览保留页")
    try check(abs(view.scaleFactor - manual) < 0.01, "刷新预览保留缩放")
    let after = view.currentDestination?.point
    try check(abs((before?.y ?? 0) - (after?.y ?? 100)) < 2, "保留页面位置")
    try check(abs((before?.x ?? 0) - (after?.x ?? 100)) < 2, "保留水平滚动")
    view.setFrameSize(NSSize(width: 480, height: 480))
    view.layoutSubtreeIfNeeded()
    try check(abs(view.scaleFactor - manual) < 0.01, "手动缩放时调整窗口大小保持比例")
    let short = examplePDF(1)
    view.replaceDocument(short)
    view.synchronize()
    try check(bridge.page == 1, "刷新后缩短文稿")
    bridge.fit()
    view.synchronize()
    try check(view.scaleFactor < manual, "恢复适宽")
    try check(bridge.percent == Int((view.scaleFactor * 100).rounded()), "缩放百分比同步")
    view.replaceDocument(short)
    let same = examplePDF(2)
    view.replaceDocument(same)
    view.synchronize()
    try check(view.autoScales, "适宽刷新后保持")
    view.replaceDocument(PDFDocument())
    view.synchronize()
    try check(bridge.page == 1, "空文稿不越界")
    PaperPreview.dismantleNSView(view, coordinator: ())
    bridge.fit()
    bridge.step(1)
    bridge.zoom(1.1)
}

#if PREVIEW_STANDALONE
@main struct PreviewTestApp {
    @MainActor static func main() throws {
        do { try runPreviewTests(); print("Preview tests passed") }
        catch { print(error.localizedDescription); exit(1) }
    }
}
#endif


@MainActor
private func readingFixture(inserted: Bool, shift: CGFloat) throws -> PDFDocument {
    let bytes = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 600, height: 800)
    guard let output = CGDataConsumer(data: bytes as CFMutableData),
          let context = CGContext(consumer: output, mediaBox: &box, nil) else {
        throw CheckFailure(message: "无法创建换页测试文稿")
    }
    for i in (inserted ? -1 : 0)..<5 {
        context.beginPDFPage(nil)
        let line = i == 2 ? "Keep this paragraph at the same location" : "Other content on page \(i)"
        let attributed = NSAttributedString(string: line,
            attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 14, nil)])
        context.textPosition = CGPoint(x: 178, y: 385 + shift)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        context.endPDFPage()
    }
    context.closePDF()
    guard let doc = PDFDocument(data: bytes as Data) else { throw CheckFailure(message:"读取换页测试文稿失败") }
    return doc
}

@MainActor
private func testReadingAnchor() throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 587, height: 471),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let bridge = PreviewBridge()
    let first = try readingFixture(inserted: false, shift: 0)
    let reader = PaperPreview(document: first, bridge: bridge).makeReader()
    window.contentView = reader
    window.layoutIfNeeded()
    defer { reader.detach(); window.orderOut(nil) }
    bridge.zoom(1.55)
    guard let page = first.page(at: 2) else { throw CheckFailure(message: "缺第 3 页") }
    reader.go(to: PDFDestination(page: page, at: CGPoint(x: 90, y: 550)))
    reader.layoutSubtreeIfNeeded()
    let reference = reader.convert(CGPoint(x: 320, y: 385), from: page)
    let zoom = reader.scaleFactor
    try check(reader.bounds.contains(reference), "锚点应在视口内")
    for (inserted, shift) in [(true, CGFloat(0)), (true, CGFloat(29)), (false, CGFloat(-20))] {
        let next = try readingFixture(inserted: inserted, shift: shift)
        reader.replaceDocument(next)
        reader.layoutSubtreeIfNeeded()
        reader.synchronize()
        guard let target = next.page(at: inserted ? 3 : 2) else { throw CheckFailure(message: "新文稿缺目标页") }
        let location = reader.convert(CGPoint(x: 320, y: 385 + shift), from: target)
        try check(abs(reference.y - location.y) < 1.2 && abs(reference.x - location.x) < 1.2,
                  "插页与文字重排时锁定原屏幕位置，原 \(reference)，新 \(location)")
        try check(abs(zoom - reader.scaleFactor) < 0.005, "插页时保留缩放")
        try check(bridge.page == (inserted ? 4 : 3), "跟随阅读文字，而非旧页码")
        guard let cover = reader.readingCover else { throw CheckFailure(message: "替换时需要新页过渡层") }
        try check(cover.hitTest(location) == nil, "过渡层不阻断双击")
        try check(reader.subviews.filter { $0 is ReadingCover }.count == 1, "高频更新最多保留一个过渡层")
        try verifyReadingCover(cover, marker: location)
    }
    guard let scroll = reader.documentView?.enclosingScrollView else { throw CheckFailure(message: "没有滚动视图") }
    let clip = scroll.contentView
    clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + 17))
    scroll.reflectScrolledClipView(clip)
    try check(reader.readingCover?.superview == nil, "滚动后立刻移除过渡层")
    let checkpoint = clip.bounds.origin
    for _ in 0..<3 {
        reader.replaceDocument(try readingFixture(inserted: false, shift: -20))
    }
    try check(abs(clip.bounds.minY - checkpoint.y) < 1.1, "连续更新没有累计漂移")
    reader.detach()
    try check(reader.readingCover?.superview == nil, "释放预览时移除过渡层")
}

@MainActor
private func verifyReadingCover(_ cover: ReadingCover, marker: CGPoint) throws {
    let rect = NSRect(x: marker.x - 135, y: marker.y - 35, width: 270, height: 75)
    guard let image = cover.bitmapImageRepForCachingDisplay(in: rect) else {
        throw CheckFailure(message: "无法读取过渡层")
    }
    cover.cacheDisplay(in: rect, to: image)
    var ink = 0
    var paper = 0
    for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: image.pixelsWide, by: 2) {
            guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.9 else { continue }
            if color.greenComponent < 0.55 { ink += 1 }
            if color.greenComponent > 0.95 { paper += 1 }
        }
    }
    try check(ink > 15 && paper > 100, "过渡层必须显示真实页面文字和纸张，墨迹 \(ink)，背景 \(paper)")
}

import AppKit
import SwiftUI

@MainActor
func runDeckPickerTests() async throws {
    let windows = try Slides.parse(Data(#"[["edit","1","插图.pptx","/tmp/插图.pptx","1","2","70","1"],["edit","1","插图.pptx","/tmp/插图.pptx","2","2","18","1"]]"#.utf8))
    let snapshot = DeckSnapshot(slides: try windows.map { try SlideLink(window: $0) }, pdf: try pickerPDF())
    let slides = snapshot.slides
    try check(DeckSelection.initial(slides, preferred: nil) == 0, "首次导入默认选中第一页")
    try check(DeckSelection.initial(slides, preferred: 18) == 1, "按永久标识选中重排后的页")
    try check(DeckSelection.initial(slides, preferred: 999) == nil, "重链找不到原页时等待用户选择")
    try check(DeckSelection.initial([], preferred: nil) == nil, "空演示文稿不能导入")
    try check(DeckSelection.move(nil, .right, count: 7) == 0, "从未选中状态进入缩略图")
    try check(DeckSelection.move(0, .left, count: 7) == 0, "左边界")
    try check(DeckSelection.move(2, .right, count: 7) == 3, "下一页")
    try check(DeckSelection.move(2, .down, count: 7) == 5, "下一行同列")
    try check(DeckSelection.move(4, .up, count: 7) == 1, "上一行同列")
    try check(DeckSelection.move(5, .down, count: 7) == 6, "尾行缺页时停留在最后一页")
    try check(DeckSelection.move(0, .down, count: 0) == nil, "空列表禁用键盘导航")
    try await testDeckPreview(snapshot)
    try drawDeckPicker(nil)
    try drawDeckPicker(nil, error: "无法读取文件，请检查权限。")
    try drawDeckPicker(DeckSnapshot(slides: [], pdf: Data()))
    try drawDeckPicker(snapshot)
    try drawDeckPicker(snapshot, preferred: 18)
    try drawDeckPicker(snapshot, preferred: 999)
    try await doubleClickSecondSlide(snapshot)
}

private func pickerPDF() throws -> Data {
    let buffer = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 1600, height: 900)
    guard let sink = CGDataConsumer(data: buffer as CFMutableData),
          let pdf = CGContext(consumer: sink, mediaBox: &box, nil) else {
        throw CheckFailure(message: "无法创建测试用演示稿 PDF")
    }
    for shade in [CGFloat(0.2), CGFloat(0.85)] {
        pdf.beginPDFPage(nil)
        pdf.setFillColor(gray: shade, alpha: 1)
        pdf.fill(box)
        pdf.endPDFPage()
    }
    pdf.closePDF()
    return buffer as Data
}

private func testDeckPreview(_ snapshot: DeckSnapshot) async throws {
    let thumbnails = DeckThumbnails(pdf: snapshot.pdf)
    let first = try await thumbnails.image(at: 0)
    let second = try await thumbnails.image(at: 1)
    let again = try await thumbnails.image(at: 0)
    try check(again === first, "短距离滚动复用已绘制的图片")
    try check(first.width == 432 && first.height == 243, "缩略图有固定的最大边长并保留比例")
    guard let a = first.dataProvider?.data, let b = second.dataProvider?.data else {
        throw CheckFailure(message: "无法读取缩略图像素")
    }
    try check(!CFEqual(a, b), "缩略图按页读取，不应都取第一页")
    for index in [-1, 2, Int.max] {
        do { _ = try await thumbnails.image(at: index) }
        catch SlideFailure.invalidPage { continue }
        throw CheckFailure(message: "未拒绝越界的缩略图")
    }
    do { _ = try await DeckThumbnails(pdf: Data()).image(at: 0) }
    catch SlideFailure.invalidPage { return }
    throw CheckFailure(message: "未拒绝空 PDF")
}

@MainActor
private func drawDeckPicker(_ snapshot: DeckSnapshot?, error: String? = nil, preferred: Int? = nil) throws {
    let view = DeckPicker(filename: "插图.pptx", snapshot: snapshot, error: error, preferredSlideID: preferred,
                          relinking: preferred != nil, onChoose: { _ in }, onCancel: {}, onRetry: {})
    let host = NSHostingView(rootView: view)
    let size = host.fittingSize
    try check(size.width >= 550 && size.height >= 360, "缩略图选择器应有足够的浏览空间")
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw CheckFailure(message: "无法显示缩略图选择器")
    }
    host.cacheDisplay(in: host.bounds, to: image)
}

@MainActor
private func doubleClickSecondSlide(_ snapshot: DeckSnapshot) async throws {
    var chosen = [Int]()
    let picker = DeckPicker(filename: "插图.pptx", snapshot: snapshot, error: nil, preferredSlideID: nil,
                            relinking: false, onChoose: { chosen.append($0) }, onCancel: {}, onRetry: {})
    let host = NSHostingView(rootView: picker)
    let bounds = NSRect(origin: .zero, size: host.fittingSize)
    host.frame = bounds
    let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.orderOut(nil) }
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    // Events go to this offscreen view only. No system-wide mouse events or visible windows.
    let point = NSPoint(x: bounds.midX, y: bounds.maxY - 145)
    guard let tile = host.hitTest(point) else { throw CheckFailure(message: "未找到第二张幻灯片") }
    for count in [1, 2] {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: count, clickCount: count, pressure: 1)
            else { throw CheckFailure(message: "无法创建缩略图单击事件") }
            if type == .leftMouseDown { tile.mouseDown(with: event) } else { tile.mouseUp(with: event) }
            try await Task.sleep(for: .milliseconds(20))
        }
        if count == 1 { try check(chosen.isEmpty, "单击只选页，不应直接导入") }
    }
    try check(chosen == [1], "双击只导入一次，页码从零开始")
}

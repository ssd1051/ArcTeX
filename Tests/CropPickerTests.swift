import AppKit
import SwiftUI

@MainActor
func runCropPickerTests() async throws {
    let initial = try SlideCrop(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
    let frame = CGRect(x: 20, y: 30, width: 800, height: 400)
    let layout = CropLayout(page: frame, crop: initial)
    try check(layout.box == CGRect(x: 220, y: 130, width: 400, height: 200), "归一化裁切框")
    try check(layout.handle(at: CGPoint(x: 420, y: 230)) == .move, "可移动范围")
    try check(layout.handle(at: CGPoint(x: 21, y: 36)) == .draw, "框外可重画")
    try check(layout.handle(at: .zero) == nil, "画布以外不响应")
    for handle in CropHandle.edges {
        let point = handle.anchor(in: layout.box)
        try check(layout.handle(at: point) == handle, "八个裁切控制点可操作")
        guard let drag = CropDrag(layout: layout, start: point) else { throw UserIssue("裁切拖动初始化失败") }
        let shift = CGPoint(x: point.x + 36, y: point.y + 30)
        let rect = drag.result(at: shift).rect
        try check(rect != initial.rect, "控制点拖动时范围变化")
        try check(CGRect(x: 0, y: 0, width: 1, height: 1).contains(rect), "范围约束")
        let beyond = drag.result(at: CGPoint(x: -600, y: 990)).rect
        try check(beyond.height > 0 && beyond.width > 0 && beyond.minX >= 0 && beyond.maxY <= 1, "不可反转控制点")
    }
    try check(CropDrag(layout: layout, start: .zero) == nil, "越界防护")
    guard let move = CropDrag(layout: layout, start: CGPoint(x: 350, y: 195)),
          let draw = CropDrag(layout: layout, start: CGPoint(x: 720, y: 380)) else {
        throw UserIssue("无法测试裁切手势")
    }
    let moved = move.result(at: CGPoint(x: 999, y: 999)).rect
    try check(moved == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), "移动保留尺寸并限制四周边界")
    try check(draw.result(at: CGPoint(x: 719, y: 379)) == initial, "误点不改变范围")
    let drawn = draw.result(at: CGPoint(x: 120, y: 80)).rect
    try check(drawn == CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75), "反向拖动新建选区")
    let preview = try cropPickerFixture(initial)
    try await cropWindowTest(preview, editing: false)
    try await cropWindowTest(preview, editing: true)
}

private func cropPickerFixture(_ suggested: SlideCrop) throws -> CropPreview {
    guard let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw UserIssue("无法创建裁切测试图") }
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    context.setFillColor(red: 0.15, green: 0.44, blue: 0.84, alpha: 1)
    context.fillEllipse(in: CGRect(x: 330, y: 190, width: 620, height: 340))
    guard let image = context.makeImage() else { throw UserIssue("无法读取裁切测试图") }
    return CropPreview(image: image, suggested: suggested)
}

@MainActor
private func findCropCanvas(_ root: NSView) -> CropCanvas? {
    if let canvas = root as? CropCanvas { return canvas }
    for child in root.subviews {
        if let found = findCropCanvas(child) { return found }
    }
    return nil
}

@MainActor
private func cropWindowTest(_ preview: CropPreview, editing: Bool) async throws {
    let initial = editing ? SlideCrop.full : preview.suggested
    var result: SlideCrop?
    let picker = CropPicker(title: "光的几何.pptx · 第 2 页", preview: preview, initial: initial, editing: editing,
                            onConfirm: { result = $0 }, onCancel: {})
    let host = NSHostingView(rootView: picker)
    let size = host.fittingSize
    let bounds = NSRect(origin: .zero, size: size)
    host.frame = bounds
    let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.orderOut(nil) }
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    try await Task.sleep(for: .milliseconds(60))
    guard let canvas = findCropCanvas(host), let rep = host.bitmapImageRepForCachingDisplay(in: bounds)
    else { throw UserIssue("未能显示裁切画布") }
    host.cacheDisplay(in: bounds, to: rep)
    try check(canvas.selection == initial, "初始范围")
    let box = canvas.layoutInfo.box
    try check(box.width > 120 && box.height > 50, "预览区足够大")
    let start = CGPoint(x: box.maxX, y: box.maxY)
    let finish = CGPoint(x: start.x - 48, y: start.y - 32)
    try simulateCropDrag(canvas, window: window, start: start, finish: finish)
    try await Task.sleep(for: .milliseconds(40))
    try check(canvas.selection.rect.width < initial.rect.width && canvas.selection.rect.height < initial.rect.height,
              "离屏画布手柄拖动")
    try check(result == nil, "拖动不保存，必须确认")
}

@MainActor
private func simulateCropDrag(_ canvas: CropCanvas, window: NSWindow, start: CGPoint, finish: CGPoint) throws {
    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
        let point = canvas.convert(kind == .leftMouseDown ? start : finish, to: nil)
        guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
            throw UserIssue("无法构造拖放测试")
        }
        switch kind {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
}

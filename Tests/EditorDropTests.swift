import AppKit
import SwiftUI

@MainActor
private final class EditorTestDrag: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggingLocation: NSPoint = .zero
    var draggedImageLocation: NSPoint { .zero }
    nonisolated var draggedImage: NSImage? { nil }
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any? { nil }
    var draggingSequenceNumber = 17
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none

    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}

    func files(_ paths: [String]) {
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
    }
}

@MainActor
func runEditorDropTests() async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: 302), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let bridge = EditorBridge()
    let a = "figures/s-1.pdf", b = "figures/s-2.pdf"
    let first = #"\includegraphics[width=\linewidth]{figures/s-1.pdf}"#
    let second = #"\includegraphics{figures/s-2.pdf}"#
    var text = "😸 你好\r\nDrop Here\n% \(first)\n\(first)\n\(first) \(second)\n"
        + String(repeating: "Line\n", count: 48) + second
    var selected = NSRange(location: 0, length: 0)
    let source = SourceEditor(text: Binding(get: { text }, set: { text = $0 }),
                              selection: Binding(get: { selected }, set: { selected = $0 }),
                              file: URL(fileURLWithPath: "/tmp/paper.tex"), fontSize: 14, bridge: bridge)
    let coordinator = source.makeCoordinator()
    let scroll = coordinator.makeScroll()
    window.contentView = scroll
    defer { window.orderOut(nil); coordinator.detach() }
    guard let view = bridge.textView as? EditorTextView, let ruler = scroll.verticalRulerView as? EditorRuler,
          let layout = view.layoutManager, let container = view.textContainer else {
        throw CheckFailure(message: "无法初始化插图编辑器")
    }
    scroll.layoutSubtreeIfNeeded()
    layout.ensureLayout(for: container)
    try check(view.registeredDraggedTypes.contains(.fileURL), "必须接收 Finder 文件 URL")
    let range = (text as NSString).range(of: "Here")
    let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                                   in: container)
    let point = NSPoint(x: rect.minX + view.textContainerOrigin.x + 1, y: rect.midY + view.textContainerOrigin.y)
    let drag = EditorTestDrag()
    defer { drag.draggingPasteboard.releaseGlobally() }
    drag.draggingDestinationWindow = window
    drag.draggingLocation = view.convert(point, to: nil)
    let original = text
    var results = [(URL, Int)]()
    bridge.onFileDrop = { results.append(($0, $1)) }
    for ext in ["pptx", "PPT", "pptm", "pps", "ppsx", "ppsm", "png", "JPG", "jpeg", "PDF"] {
        let path = "/tmp/图 01.\(ext)"
        drag.files([path])
        try check(view.draggingEntered(drag) == .copy && view.draggingUpdated(drag) == .copy, "允许拖入 " + ext)
        try check(view.prepareForDragOperation(drag) && view.performDragOperation(drag), "接收 " + ext)
        view.concludeDragOperation(drag)
        try check(results.last?.0.path == path && results.last?.1 == range.location, "UTF16 精确放置 " + ext)
    }
    try check(results.count == 10 && text == original, "只调用一次，等待选择前不改源文")
    for rejected in [["/tmp/test.bib"], ["/tmp/test.pdf", "/tmp/a.pptx"]] {
        drag.files(rejected)
        try check(view.draggingEntered(drag).isEmpty && !view.performDragOperation(drag), "不插入无效路径")
        view.draggingExited(drag)
    }
    drag.files(["/tmp/test.pptx"])
    drag.draggingSourceOperationMask = .move
    try check(view.draggingEntered(drag).isEmpty, "绝不移动演示稿")
    view.draggingExited(drag)
    drag.draggingSourceOperationMask = .copy
    try check(results.count == 10 && text == original, "拒绝无效拖放时无副作用")
    let buttons = {
        scroll.layoutSubtreeIfNeeded()
        return ruler.subviews.compactMap { $0 as? NSButton }.sorted { $0.frame.minY < $1.frame.minY }
    }
    try check(buttons().isEmpty, "普通图片不显示 PowerPoint 编辑按钮")
    var edits = [String]()
    var crops = [String]()
    bridge.onEditFigure = { edits.append($0) }
    bridge.onCropFigure = { crops.append($0) }
    bridge.linkedFigurePaths = [a, b]
    let visible = buttons()
    try check(visible.count == 2, "注释、离屏图片和同一行多个图不重复生成按钮，实际 \(visible.count)")
    if let button = visible.first {
        try check(button.title == "Edit ▾" && button.toolTip?.contains(a) == true, "编辑入口显示下拉提示和对应文件")
        let hit = NSPoint(x: button.frame.midX, y: button.frame.midY)
        try check(ruler.hitTest(ruler.convert(hit, to: ruler.superview)) === button, "行号栏可点击")
        guard let single = button.menu, let multi = visible.last?.menu else {
            throw CheckFailure(message: "单图和多图均应提供 Edit 选项")
        }
        try checkFigureActions(single)
        single.performActionForItem(at: 0)
        single.performActionForItem(at: 1)
        try check(edits == [a] && crops == [a] && text == original, "单图菜单分别打开 PPT 和裁切窗口，不改源码")
        try check(multi.items.map(\.title) == [a, b], "同一行多图按文件路径区分")
        guard let left = multi.items.first?.submenu, let right = multi.items.last?.submenu else {
            throw CheckFailure(message: "每张图片都需要独立的操作菜单")
        }
        try checkFigureActions(left)
        try checkFigureActions(right)
        left.performActionForItem(at: 0)
        right.performActionForItem(at: 1)
        try check(edits == [a, a] && crops == [a, b], "多图菜单访问对应的图片")
        bridge.linkedFigurePaths = [a]
        right.performActionForItem(at: 1)
        try check(crops == [a, b], "解除链接后不执行过期的裁切命令")
        bridge.linkedFigurePaths = [a, b]
        let previous = button.frame.minY
        bridge.replace(NSRange(location: 0, length: 0), with: "New\n")
        try check((buttons().first?.frame.minY ?? 0) > previous, "插入新行后按钮移动")
        single.performActionForItem(at: 0)
        try check(edits == [a, a], "行号变化后不执行旧菜单")
        view.undoManager?.undo()
        try check(text == original, "原生撤销保持有效")
    }
    bridge.linkedFigurePaths = [b]
    try check(buttons().count == 1, "移除绑定后立即更新")
    view.scrollRangeToVisible(NSRange(location: text.utf16.count, length: 0))
    let end = buttons()
    try check(end.count == 1 && end.first?.toolTip?.contains(b) == true, "滚动至末行显示正确按钮")
    guard let endMenu = end.first?.menu else { throw CheckFailure(message: "滚动后未创建菜单") }
    endMenu.performActionForItem(at: 0)
    try check(edits == [a, a, b], "滚动后仍编辑正确文件")
    coordinator.update(SourceEditor(text: source.$text, selection: source.$selection,
                                    file: URL(fileURLWithPath: "/tmp/another.tex"), fontSize: 14, bridge: bridge))
    endMenu.performActionForItem(at: 1)
    try check(crops == [a, b], "相同源码切换文件后旧菜单失效")
    coordinator.update(SourceEditor(text: source.$text, selection: source.$selection,
                                    file: URL(fileURLWithPath: "/tmp/refs.bib"), fontSize: 16, bridge: bridge))
    try check(buttons().isEmpty && view.draggingEntered(drag).isEmpty, "非 LaTeX 文件不启用导入和编辑")
    view.draggingExited(drag)
}

@MainActor
private func checkFigureActions(_ menu: NSMenu) throws {
    try check(menu.items.map(\.title) == ["Edit in PowerPoint", "Adjust Crop…"], "Edit 菜单应同时支持 PowerPoint 和裁切")
    try check(menu.items.allSatisfy { $0.image != nil && $0.target != nil && $0.action != nil }, "两个操作应有图标且可用")
}

#if EDITOR_DROP_CHECK
@main struct EditorDropRunner {
    @MainActor static func main() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        do { try runEditorTests(); try await runEditorDropTests(); print("Editor drop tests passed") }
        catch { print(error); exit(1) }
    }
}
#endif

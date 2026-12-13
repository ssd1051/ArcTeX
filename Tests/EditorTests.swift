import AppKit
import SwiftUI

@MainActor
func runEditorTests() throws {
    _ = NSApplication.shared
    let source = #"\section{标题} 与 $a+1$  % 注释"# + "\r\n😺 测试\n"
    let lines = EditorLines(source)
    try check(lines.starts == [0, (source as NSString).range(of: "😺").location, source.utf16.count], "CRLF / 中文行号")
    try check(lines.index(at: 0) == 0 && lines.index(at: source.utf16.count) == 2, "行号边界")
    try check(EditorLines("").starts == [0], "空文件第一行")
    try check(EditorLines("a\nb\nc").index(at: 3) == 1, "定位逻辑行")

    let bridge = EditorBridge()
    var content = source
    var mark = (source as NSString).range(of: "标题")
    let document = URL(fileURLWithPath: "/tmp/one.tex")
    let editor = SourceEditor(text: Binding(get: { content }, set: { content = $0 }),
                              selection: Binding(get: { mark }, set: { mark = $0 }),
                              file: document, fontSize: 14, bridge: bridge)
    let coordinator = editor.makeCoordinator()
    let scroll = coordinator.makeScroll()
    guard let view = bridge.textView, let layout = view.layoutManager else {
        throw CheckFailure(message: "未绑定编辑器")
    }
    try check(view.isEditable && !view.isRichText && view.allowsUndo && view.usesFindBar, "纯文本原生编辑与查找")
    try check(scroll.rulersVisible && scroll.hasVerticalRuler && !scroll.hasHorizontalScroller, "行号与自动折行")
    try check(view.string == source && view.selectedRange() == mark, "初始化选区")
    let colors = ["section", "标题", "a+1", "注释"].compactMap { term in
        layout.temporaryAttribute(.foregroundColor, atCharacterIndex: (source as NSString).range(of: term).location,
                                  effectiveRange: nil) as? NSColor
    }
    try check(Set(colors).count == 4, "命令、参数、公式和注释配色")
    bridge.replace(mark, with: "新标题")
    try check(content == source.replacingOccurrences(of: "标题", with: "新标题"), "无损替换选区")
    try check(mark == view.selectedRange() && mark.length == 0, "同步替换后的光标")
    try check(view.undoManager?.canUndo == true, "可撤销")
    view.undoManager?.undo()
    try check(view.string == source && content == source, "单步撤销源码与绑定")
    view.undoManager?.redo()
    try check(content.contains("新标题"), "重做")
    let current = content
    bridge.replace(NSRange(location: NSNotFound, length: 0), with: "invalid")
    bridge.replace(NSRange(location: 0, length: Int.max), with: "invalid")
    try check(content == current, "拒绝无效选区")
    bridge.reveal((content as NSString).range(of: "测试"))
    try check(mark == (content as NSString).range(of: "测试"), "跳转选中")
    content = "另一篇文章"
    mark = NSRange(location: 0, length: 0)
    coordinator.update(SourceEditor(text: editor.$text, selection: editor.$selection,
                                    file: URL(fileURLWithPath: "/tmp/two.tex"), fontSize: 16, bridge: bridge))
    try check(view.string == content && view.font?.pointSize == 16, "切换文件和字号")
    try check(view.undoManager?.canUndo == false, "跨文件撤销隔离")
    // SwiftUI can request a refresh with the previous value between AppKit's
    // text storage change and its delegate callback. Reproduce that ordering.
    let stale = SourceEditor(text: .constant("旧版本"), selection: .constant(mark),
                             file: URL(fileURLWithPath: "/tmp/two.tex"), fontSize: 16, bridge: bridge)
    view.undoManager?.registerUndo(withTarget: coordinator) { target in
        MainActor.assumeIsolated { target.update(stale) }
    }
    view.undoManager?.undo()
    try check(view.string == content, "撤销期间不应回写 SwiftUI 过期快照")
    view.insertText("汉字", replacementRange: view.selectedRange())
    try check(content == "汉字另一篇文章", "汉字输入")
    try check(mark == NSRange(location: 2, length: 0), "汉字输入后光标")
    view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                       replacementRange: view.selectedRange())
    try check(content == "汉字另一篇文章" && view.hasMarkedText(), "组合输入尚未提交")
    view.insertText("你", replacementRange: view.markedRange())
    try check(content == "汉字你另一篇文章", "组合输入完成")
    bridge.replace(NSRange(location: 0, length: content.utf16.count), with: "a\n% note\n")
    let deleted = (content as NSString).range(of: "%")
    bridge.replace(deleted, with: "")
    try check(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 3, effectiveRange: nil) == nil,
              "删除评论符号后重着色")
    bridge.replace(NSRange(location: 2, length: 0), with: "%")
    bridge.replace(NSRange(location: 4, length: 0), with: "\n")
    try check(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 5, effectiveRange: nil) == nil,
              "拆分行后重着色")
    let snapshot = content
    bridge.replace(NSRange(location: 0, length: content.utf16.count), with: "")
    try check(content.isEmpty && view.string.isEmpty, "清空文稿")
    bridge.replace(NSRange(location: 0, length: 0), with: snapshot)
    try check(content == snapshot, "在空文件插入")
    if let rendered = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) {
        scroll.cacheDisplay(in: scroll.bounds, to: rendered)
        try check(rendered.pixelsWide > 10, "离屏绘制")
    }
    let paragraph = String(repeating: "中文测试  ", count: 100)
    bridge.replace(NSRange(location: 0, length: content.utf16.count), with: paragraph)
    guard let container = view.textContainer else { throw CheckFailure(message: "未创建文本容器") }
    layout.ensureLayout(for: container)
    try check(layout.usedRect(for: container).height > 60, "长段正常折行")
    try check(layout.usedRect(for: container).width <= scroll.bounds.width, "内容不超出右边缘")
    let normalized = "é"
    let decomposed = "e\u{0301}"
    bridge.replace(NSRange(location: 0, length: content.utf16.count), with: normalized)
    bridge.replace(NSRange(location: 0, length: normalized.utf16.count), with: decomposed)
    try check(content.utf8.elementsEqual(decomposed.utf8), "字符编码必须保持原样")
    SourceEditor.dismantleNSView(scroll, coordinator: coordinator)
    try check(bridge.textView == nil, "释放编辑器")
}

#if EDITOR_STANDALONE
@main struct EditorTestApp {
    @MainActor static func main() throws {
        try runEditorTests()
        print("Editor tests passed")
    }
}
#endif

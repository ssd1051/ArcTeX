import AppKit
import SwiftUI

@MainActor
func runEditorDiagnosticsTests() throws {
    _ = NSApplication.shared
    let bridge = EditorBridge()
    var chosen = [Int]()
    bridge.onDiagnostic = { chosen.append($0) }
    let path = "figures/slide-12345678-f.pdf"
    bridge.linkedFigurePaths = [path]
    let first = #"\section{中文 🪐}"#
    let line = #"\includegraphics[width=\linewidth]{\#(path)}"#
    let source = first + "\r\n" + line + "\n" + String(repeating: "wrapped ", count: 11)
        + "\n" + String(repeating: "Subsection\n", count: 60) + "End."
    let lastLine = EditorLines(source).starts.count
    let initial = NSRange(location: 0, length: 0)
    let model = SourceEditor(text: .constant(source), selection: .constant(initial),
                             file: Portable.temp.appendingPathComponent("main.tex"), fontSize: 14, bridge: bridge)
    let coordinator = model.makeCoordinator()
    let scroll = coordinator.makeScroll()
    let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 370, height: 290), styleMask: [.titled],
                        backing: .buffered, defer: false)
    host.contentView = scroll
    defer { coordinator.detach(); host.orderOut(nil) }
    guard let view = bridge.textView as? EditorTextView, let ruler = scroll.verticalRulerView as? EditorRuler,
          let layout = view.layoutManager, let container = view.textContainer else { throw UserIssue("无法创建诊断编辑器") }
    func badges() -> [EditorDiagnosticButton] {
        scroll.layoutSubtreeIfNeeded()
        return ruler.subviews.compactMap { $0 as? EditorDiagnosticButton }.sorted { $0.line < $1.line }
    }
    layout.ensureLayout(for: container)
    try check(badges().isEmpty, "无报错时不创建错误标记")
    let oldWidth = ruler.ruleThickness
    let originalColor = layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 1, effectiveRange: nil) as? NSColor
    bridge.diagnosticMarks = [0: "无效", 2: "找不到图片", 3: "缺少右括号", lastLine: "缺少结束命令", Int.max: "超出文稿"]
    let buttons = badges()
    try check(buttons.map(\.line) == [2, 3] && buttons[0].toolTip?.contains("找不到图片") == true,
              "只标记有效的可见行，行号从 1 开始")
    guard let badge = buttons.first, let edit = ruler.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.menu != nil })
    else { throw UserIssue("同一行必须保留错误标记和 PPT 菜单") }
    let language = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(language) }
    for locale in InterfaceLanguage.allCases {
        InterfaceLanguage.activate(locale)
        badge.configure(line: 2, message: "找不到图片")
        try check(badge.toolTip == (locale == .english ? "Line 2 · 找不到图片" : "第 2 行 · 找不到图片"),
                  "Reused diagnostic badges should follow the interface language")
    }
    InterfaceLanguage.activate(language)
    try check(!badge.frame.intersects(edit.frame) && abs(badge.frame.midY - edit.frame.midY) < 1.1,
              "错误标记不能挡住 PPT 菜单")
    let center = NSPoint(x: badge.frame.midX, y: badge.frame.midY)
    try check(ruler.hitTest(ruler.convert(center, to: ruler.superview)) === badge, "错误标记可点击")
    badge.performClick(nil)
    try check(chosen == [2] && view.selectedRange() == initial && view.string == source, "点击只传回正确源行")
    let wrapped = view.diagnosticBackgrounds(in: view.visibleRect)
    try check(wrapped.count > 2, "折行应覆盖全部可见片段")
    if let image = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) {
        scroll.cacheDisplay(in: scroll.bounds, to: image)
    }
    let color = layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 1, effectiveRange: nil) as? NSColor
    try check(color == originalColor && color != nil && ruler.ruleThickness == oldWidth, "不改变语法色和折行宽度")
    bridge.diagnosticMarks = [lastLine: "末行错误"]
    badge.performClick(nil)
    try check(chosen == [2] && badges().isEmpty, "已经失效的标记不触发旧诊断")
    view.scrollRangeToVisible(NSRange(location: source.utf16.count, length: 0))
    let bottom = badges()
    try check(bottom.map(\.line) == [lastLine], "滚动后显示正确行")
    bottom.first?.performClick(nil)
    try check(chosen == [2, lastLine], "末行能打开相应错误")
    bridge.diagnosticMarks = [:]
    try check(badges().isEmpty && view.diagnosticBackgrounds(in: view.visibleRect).isEmpty, "清空错误后恢复普通颜色")
}

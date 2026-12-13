import AppKit
import SwiftUI
import PDFKit

@MainActor func runOriginalPageTests() async throws {
    let root = Portable.temp.appendingPathComponent("origin-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let main = root.appendingPathComponent("base.tex")
    let text = #"""
    \documentclass{article}
    \begin{document}
    Top text before editing.

    Original sentence about geometry.

    The text below stays visible.
    \newpage Next page.
    \end{document}
    """#
    try Data(text.utf8).write(to: main)
    let studio = Studio(remember: false)
    defer { studio.stop() }
    try studio.open(root)
    let host = NSHostingView(rootView: StudioView(studio: studio))
    let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1300,height:760),
                          styleMask:[.titled], backing:.buffered, defer:false)
    window.contentView = host
    window.layoutIfNeeded()
    try await waitUntil { !studio.compiling }
    try await Task.sleep(for:.milliseconds(120))
    guard let pdf = studio.pdf, let page = pdf.page(at: 0), let old = pdf.findString("Original", withOptions: []).first,
          let reader = studio.preview.pdfView as? PaperReader else { throw UserIssue("没有 PDF") }
    let position = old.bounds(for:page)
    let oldDocument = studio.data
    let range = (studio.text as NSString).range(of:"Original")
    studio.editor.replace(range, with:"Updated")
    try await waitUntil { reader.inlinePage != nil || studio.buildError || !studio.previewStale }
    guard let patch = reader.inlinePage else { throw UserIssue("未在 PDF 原页更新") }
    try check(patch.superview === reader.documentView, "改动必须位于 PDF 连续页面内部")
    try check(patch.hitTest(.zero) == nil, "不遮挡原生事件")
    let onPage = reader.convert(patch.convert(patch.bounds,to:reader), to:page)
    try check(onPage.contains(CGPoint(x: position.midX,y: position.midY)), "覆盖原单词 \(onPage) \(position)")
    if let below = pdf.findString("below", withOptions: []).first {
        let other = below.bounds(for: page)
        try check(!onPage.contains(CGPoint(x:other.midX, y:other.midY)), "不可覆盖下一段")
    }
    try check(studio.data == oldDocument && page.annotations.isEmpty, "局部更新不污染导出的 PDF")
    try check(patch.proof.document.string?.contains("Updated") == true, "原地显示新内容")
    if let rep = patch.bitmapImageRepForCachingDisplay(in: patch.bounds) {
        patch.cacheDisplay(in:patch.bounds,to:rep)
        var ink = 0
        for y in 0..<rep.pixelsHigh {
            for x in stride(from:0,to:rep.pixelsWide,by:2) {
                if let c = rep.colorAt(x:x,y:y)?.usingColorSpace(.sRGB), c.greenComponent < 0.6 && c.alphaComponent > 0.6 { ink += 1 }
            }
        }
        try check(ink > 16, "不能只绘制空白遮罩")
    }
    studio.preview.zoom(1.25)
    try await Task.sleep(for:.milliseconds(60))
    let scaled = reader.convert(patch.convert(patch.bounds, to:reader), to:page)
    try check(abs(scaled.minY-onPage.minY)<2.0, "缩放后局部文字仍对应原页")
    try await waitUntil { !studio.previewStale && !studio.compiling }
    try check(studio.pdf?.string?.contains("Updated") == true && reader.inlinePage == nil, "整篇编译后无旧片段残留")
    window.orderOut(nil)
}

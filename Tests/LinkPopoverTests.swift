import AppKit
import SwiftUI

@MainActor func runLinkPopoverTests() async throws {
    let root = Portable.temp.appendingPathComponent("popover-\(UUID())", isDirectory:true)
    let main = try Workspace.create(at:root)
    defer { try? FileManager.default.removeItem(at:root) }
    let studio = Studio(remember:false)
    try studio.openMain(main,live:false,editOnly:false)
    let monitor = studio.monitor
    let sample = try Data(contentsOf:URL(fileURLWithPath:"Resources/Example/figures/prism.pdf"))
    let targets = try (0..<6).map { _ in try Workspace.writeFigure(sample,in:root) }
    studio.edit(targets.map { "\\includegraphics{\($0)}" }.joined(separator:"\n"))
    try studio.flush()
    let deck = root.appendingPathComponent("论文插图.pptx")
    for (i,path) in targets.enumerated() {
        let slide = try SlideLink(deckPath:deck.path,slideID:300+i,title:deck.lastPathComponent,initialPage:i+1)
        try monitor.add(path:path,slide:slide,bytes:sample,replacing:nil)
    }
    // Simulate one expired reference and retain one and the same host during removals.
    studio.edit(targets.dropLast().map { "\\includegraphics{\($0)}" }.joined(separator:"\n"))
    try studio.flush()
    monitor.fetch = { slides in Dictionary(uniqueKeysWithValues: slides.map {($0,sample)}) }
    monitor.refreshNow()
    try await waitUntil { !monitor.syncing }
    try check(monitor.problems.count == 1, "过期引用提示")
    let panel = LinkPopoverAnchor(frame:NSRect(x:0,y:0,width:100,height:25))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:480,height:610),styleMask:[.borderless],
                          backing:.buffered,defer:false)
    window.contentView = NSView(frame:NSRect(x:0,y:0,width:480,height:610))
    window.contentView?.addSubview(panel)
    panel.frame.origin = CGPoint(x:150,y:25)
    window.center()
    window.isReleasedWhenClosed = false
    defer { panel.close(); window.orderOut(nil); studio.stop() }
    var dismissals = 0
    #if POPOVER_LIVE
    window.isOpaque = false
    window.backgroundColor = .clear
    window.orderBack(nil)
    #endif
    panel.present(studio:studio,monitor:monitor) { dismissals += 1 }
    try await Task.sleep(for:.milliseconds(230))
    var heights = [CGFloat]()
    for remaining in (1...6).reversed() {
        try check(monitor.links.count == remaining, "同一弹窗更新")
        try await Task.sleep(for:.milliseconds(160))
        let size = panel.popover.contentSize
        try check(abs(size.width-375) < 1 && size.height > 120 && size.height < 630, "有效弹窗尺寸 \(size)")
        heights.append(size.height)
        #if POPOVER_LIVE
        guard let popWindow = panel.popover.contentViewController?.view.window else { throw UserIssue("弹窗意外消失") }
        let anchor = window.convertToScreen(panel.convert(panel.bounds,to:nil))
        print("Live popover", remaining, "height", size.height, "gap",popWindow.frame.minY-anchor.maxY)
        try check(abs(popWindow.frame.minY-anchor.maxY) < 30, "弹窗必须贴合按钮")
        if remaining == 3, let view = panel.popover.contentViewController?.view {
            try capture(view, as:"LinkPopover")
        }
        #endif
        // Keep the expired row to the end of the small list.
        let index = remaining == 3 ? remaining-1 : 0
        monitor.remove(monitor.links[index])
    }
    try await Task.sleep(for:.milliseconds(240))
    print("Popover heights", heights)
    try check(abs(heights[0]-heights[1]) < 1 && heights[3] > heights[4] + 68 && heights[4] > heights[5] + 48,
              "内容溢出时限高，删除过期和普通行后自动收缩")
    try check(monitor.links.isEmpty && !panel.popover.isShown && dismissals == 1, "删除最后一项关闭且只关闭一次")
}

import AppKit
import SwiftUI

@MainActor
func runLinkViewTests() throws {
    let studio = Studio(remember: false)
    defer { studio.stop() }
    let monitor = studio.monitor
    let decks = try Slides.parse(Data(#"[["edit","1","图形研究.pptx","/tmp/图形研究.pptx","2","3","54","1"]]"#.utf8))
    try renderLinkUI(LinkButton(studio: studio, monitor: monitor))
    try renderLinkUI(LinkPicker(studio: studio))
    studio.text = #"\includegraphics{figures/first.pdf} \includegraphics{figures/second.pdf}"#
    studio.slideTarget = studio.target
    studio.linkImages = FigureEdit.images(in: studio.text)
    studio.slides = decks
    let initial = LinkPicker(studio: studio)
    try check(!initial.hasTarget, "初次须选定插图")
    studio.selectLinkImage(1)
    try check(initial.hasTarget, "可选择第二幅图")
    try renderLinkUI(initial)
    studio.slideQuerying = true
    try renderLinkUI(initial)
    studio.slideQuerying = false
    studio.slidesError = "请先保存演示文稿"
    try renderLinkUI(initial)
    studio.slides = []
    studio.slidesError = "请在系统设置中允许自动化"
    try renderLinkUI(initial)
    try renderLinkUI(LinkManager(studio: studio, monitor: monitor))
    let slide = try SlideLink(window: decks[0])
    let item = FigureLink(path: "figures/slide-12345678-1.pdf", source: "chapters/intro.tex",
                          slide: slide, paused: false, checksum: String(repeating: "a", count: 64))
    try renderLinkUI(LinkRow(studio: studio, monitor: monitor, link: item))
    try renderLinkUI(LinkRow(studio: studio, monitor: monitor, link: item.pausing(true)))
    let root = Portable.temp.appendingPathComponent("LinkPicker-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let main = try Workspace.create(at: root)
    let data = try Data(contentsOf: URL(fileURLWithPath: "Resources/Example/figures/prism.pdf"))
    let path = try Workspace.writeFigure(data, in: root)
    try Data("\\includegraphics{\(path)}".utf8).write(to: main)
    try studio.openMain(main, live: false)
    try monitor.add(path: path, slide: slide, bytes: data, replacing: nil)
    try renderLinkUI(LinkBadge(studio: studio, monitor: monitor))
    try renderLinkUI(LinkManager(studio: studio, monitor: monitor))
    guard let saved = monitor.links.first else { throw UserIssue("未找到测试链接") }
    monitor.toggle(saved)
    try renderLinkUI(LinkBadge(studio: studio, monitor: monitor))
    try renderLinkUI(LinkManager(studio: studio, monitor: monitor))
}
@MainActor
private func renderLinkUI<V: View>(_ view: V) throws {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 406)
    host.layoutSubtreeIfNeeded()
    try check(host.fittingSize.height > 0, "链接弹窗应可见")
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw UserIssue("链接视图绘制失败")
    }
    host.cacheDisplay(in: host.bounds, to: bitmap)
}

#if LINK_VIEW_STANDALONE
@main struct LinkViewTestRunner {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        try runLinkViewTests()
        print("Link view tests passed")
    }
}
#endif

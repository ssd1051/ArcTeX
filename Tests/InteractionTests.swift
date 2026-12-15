import AppKit
import SwiftUI
import PDFKit

@MainActor
func runInteractionTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Interaction-\(UUID())")
    defer { try? fm.removeItem(at: root) }
    let main = try Workspace.create(at: root)
    let source = #"""
    \documentclass{article}
    \begin{document}
    A brief paper.
    \end{document}
    """#
    try Data(source.utf8).write(to: main)
    let image = try Data(contentsOf: URL(fileURLWithPath: "Resources/Example/figures/prism.pdf"))
    let input = Data(#"[["edit","1","Light.pptx","/test/Light.pptx","2","3","4","1"],["show","1","Glass.pptx","/test/Glass.pptx","5","7","5","2"]]"#.utf8)
    let entries = try Slides.parse(input)
    let studio = Studio(remember: false)
    studio.services = EditorServices(
        propose: { service, instruction, selection, update in
            guard service == .codex, instruction == "Shorten", selection == "A brief paper." else {
                throw UserIssue("Invalid instruction")
            }
            update("A short")
            try await Task.sleep(for: .milliseconds(100))
            return "A short paper."
        },
        slides: { entries },
        export: { item in
            guard item.title == "Light.pptx", item.page == 2 else { throw SlideFailure.stale }
            return image
        })
    try studio.openMain(main, live: false)
    let host = NSHostingView(rootView: StudioView(studio: studio))
    let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1040,height:650), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    let bridge = studio.editor
    bridge.reveal((studio.text as NSString).range(of:"A brief paper."))
    studio.toggleAI()
    studio.prompt = "Shorten"
    studio.generate()
    try await waitUntil { !studio.generating }
    try check(studio.suggestion == "A short paper." && studio.text == source, "确认前不改源码")
    try drawView(AssistantPane(studio: studio))
    studio.acceptAI()
    try check(studio.text.contains("A short paper.") && !studio.showAI, "确认后替换")
    studio.toggleAI()
    studio.prompt = "Failure"
    studio.generate()
    try await waitUntil { !studio.generating }
    try check(studio.aiError != nil, "显示失败错误")
    try drawView(AssistantPane(studio: studio))
    studio.toggleAI()
    let location = (studio.text as NSString).range(of: #"\end{document}"#).location
    bridge.reveal(.init(location: location, length: 0))
    studio.chooseSlide(quick: true)
    try await waitUntil { !studio.slideQuerying }
    try check(studio.slides.count == 2 && studio.showSlides, "多文稿需要选择")
    try drawView(SlidePicker(studio: studio))
    studio.importSlide(entries[0])
    try await finishChoosingCrop(studio)
    try await waitUntil { !studio.importing }
    try check(studio.text.contains(#"\usepackage{graphicx}"#) && studio.text.contains("figures/slide-"), "插入当前页且补 graphicx")
    try check(try Workspace.read(main) == studio.text, "插图后写盘")
    try check(studio.monitor.links.first?.slide.slideID == entries[0].slideID, "工具栏导入可跳回原幻灯片")
    let after = studio.text
    studio.services.slides = { [entries[1]] }
    studio.chooseSlide(quick: true)
    try await waitUntil { !studio.importing && !studio.slideQuerying }
    try check(studio.problem != nil && studio.text == after, "单文稿自动导出时页已变，禁止插入")
    studio.problem = nil
    studio.services.slides = { throw SlideFailure.permission }
    studio.chooseSlide(quick: false)
    try await waitUntil { !studio.slideQuerying }
    try check(studio.slidesError?.contains("Automation") == true, "自动化权限引导")
    try drawView(SlidePicker(studio: studio))
    studio.showSlides = false
    try drawView(ProjectMenu(studio: studio, visible: .constant(true)))
    studio.compile()
    try await waitUntil { !studio.compiling }
    try check(studio.pdf?.pageCount == 1, "PDF 插入后能用 Tectonic 编译 \(studio.log)")
    try check(studio.pdf?.string?.contains("short") == true, "AI 修改已进入 PDF")
    studio.stop()
    window.orderOut(nil)
    try testMenus()
}

@MainActor
private func drawView<V: View>(_ view: V) throws {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 410, height: 350)
    host.layoutSubtreeIfNeeded()
    try check(host.fittingSize.height > 0, "弹出视图必须能布局")
    if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: image)
    }
}

@MainActor
private func testMenus() throws {
    let original = NSApp.mainMenu
    defer { NSApp.mainMenu = original }
    let menuStudio = Studio(remember: false)
    let delegate = FolioDelegate(studio: menuStudio)
    delegate.configureMenu()
    let commands = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
    for title in ["About ArcTeX", "Hide ArcTeX", "Quit ArcTeX"] {
        try check(commands.contains { $0.title == title }, "应用菜单名称 " + title)
    }
    guard let policies = commands.first(where: { $0.title == "PowerPoint Sync Mode" })?.submenu else {
        throw CheckFailure(message: "Missing PowerPoint sync controls")
    }
    try check(policies.items.count == 4 && menuStudio.monitor.updatePolicy == .live, "Four modes, live by default")
    for (index, policy) in SlideUpdatePolicy.allCases.enumerated() {
        policies.performActionForItem(at: index)
        policies.delegate?.menuNeedsUpdate?(policies)
        try check(menuStudio.monitor.updatePolicy == policy && policies.items[index].state == .on, "Select " + policy.title)
    }
    try check(!menuStudio.autoDiagnose, "Automatic analysis needs per-project consent")
    for (name, key) in [("AI Settings…", ","), ("Build Diagnostics & History", "d")] {
        guard let item = commands.first(where: { $0.title == name }), let menu = item.menu else {
            throw CheckFailure(message: "Missing menu item " + name)
        }
        let flags: NSEvent.ModifierFlags = key == "," ? [.command] : [.command, .shift]
        try check(item.keyEquivalent == key && item.keyEquivalentModifierMask == flags, "Shortcut for " + name)
        menu.performActionForItem(at: menu.index(of: item))
    }
    try check(menuStudio.showAISettings && menuStudio.showLog, "Settings and diagnostics commands open their panels")
    let controlled = commands.filter { $0.target === delegate }
    try check(controlled.count >= 12, "文稿菜单和快捷键")
    for item in controlled {
        guard let selector = item.action else { throw UserIssue("未配置菜单操作") }
        try check(delegate.responds(to: selector), "菜单操作不存在 \(item.title)")
    }
    try check(commands.contains { $0.keyEquivalent == "k" && $0.title == "AI Edit" }, "AI 快捷键")
}

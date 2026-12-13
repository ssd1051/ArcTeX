import AppKit
import SwiftUI

@MainActor
func runAutosaveTests() async throws {
    let root = Portable.temp.appendingPathComponent("AutoSave-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let main = try Workspace.create(at: root)
    let references = try Workspace.newFile(named: "参考文献.bib", in: root)
    let style = try Workspace.newFile(named: "style.sty", in: root)
    let studio = Studio(remember: false)
    defer { studio.stop() }
    try studio.openMain(main, live: false)
    try studio.select(references)
    for step in 1...16 {
        studio.edit("题目 \(step)")
        try await Task.sleep(for: .milliseconds(155))
    }
    let checkpoint = try Workspace.read(references)
    try check(checkpoint.hasPrefix("题目 "), "持续输入过程中应在短时间内落盘")
    try await Task.sleep(for: .milliseconds(550))
    try check(try Workspace.read(references) == "题目 16", "防抖后最终版本落盘")
    try check(!studio.compiling && studio.pdf == nil, "关闭实时编译不影响自动保存")
    try studio.select(style)
    studio.edit("% 标题")
    try studio.select(main)
    try check(try Workspace.read(style) == "% 标题", ".sty 切换时应保存")
    try await checkAutosaveLifecycle(studio)
}

@MainActor
private func checkAutosaveLifecycle(_ studio: Studio) async throws {
    let delegate = FolioDelegate(studio: studio)
    let note = Notification(name: NSWindow.didResignKeyNotification)
    let main = studio.file
    studio.edit("window focus")
    delegate.windowDidResignKey(note)
    try check(try Workspace.read(main) == "window focus", "窗口失焦时立即保存")
    studio.edit("background")
    delegate.applicationWillResignActive(Notification(name: NSApplication.willResignActiveNotification))
    try check(try Workspace.read(main) == "background", "切到其他应用时立即保存")
    try testUncommittedInput(studio, delegate: delegate)

    studio.edit("dirty version")
    try Data("external edit".utf8).write(to: main)
    delegate.windowDidResignKey(note)
    try check(studio.dirty && studio.saveError != nil, "后台保存遇到冲突不能丢失本地草稿")
    try await Task.sleep(for: .milliseconds(500))
    try check(try Workspace.read(main) == "external edit", "防抖后不得强行覆盖外部更改")
    try studio.reload()
    studio.edit("close window")
    let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
    try check(delegate.windowShouldClose(window), "正常保存后可以关窗")
    try check(try Workspace.read(main) == "close window", "关闭窗口前写入文件")
    studio.edit("quit")
    try check(delegate.applicationShouldTerminate(NSApp) == .terminateNow, "正常保存后可以退出")
    try check(try Workspace.read(main) == "quit", "退出前写入文件")
}

@MainActor
private func testUncommittedInput(_ studio: Studio, delegate: FolioDelegate) throws {
    let source = SourceEditor(text: Binding(get: { studio.text }, set: { studio.edit($0) }),
                              selection: Binding(get: { studio.selection }, set: { studio.selection = $0 }),
                              file: studio.file, fontSize: studio.font, bridge: studio.editor)
    let coordinator = source.makeCoordinator()
    let scroll = coordinator.makeScroll()
    defer { SourceEditor.dismantleNSView(scroll, coordinator: coordinator) }
    guard let view = studio.editor.textView else { throw UserIssue("初始化编辑器失败") }
    view.insertText("论文", replacementRange: .init(location: 0, length: view.string.utf16.count))
    view.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                       replacementRange: view.selectedRange())
    delegate.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    try check(try Workspace.read(studio.file) == "论文", "不要保存中文输入法未提交的拼音")
    view.insertText("中", replacementRange: view.markedRange())
    delegate.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    try check(try Workspace.read(studio.file) == "论文中", "提交后的汉字应正常保存")
}

#if AUTOSAVE_CHECK
@main struct AutosaveRunner {
    @MainActor static func main() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        do {
            try await runAutosaveTests()
            print("✓ Autosave")
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
#endif

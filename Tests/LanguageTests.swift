import AppKit
import SwiftUI

@MainActor
func runLanguageTests() async throws {
    let settings = Portable.temp.appendingPathComponent("language-\(UUID()).plist")
    defer { try? FileManager.default.removeItem(at: settings) }
    let prefs = AppPreferences(file: settings)
    try check(InterfaceLanguage.saved(in: prefs) == .english, "New users start in English")
    prefs.set("invalid", forKey: InterfaceLanguage.key)
    try check(InterfaceLanguage.saved(in: prefs) == .english, "Unknown locales fall back to English")
    let original = NSApp.mainMenu
    let studio = Studio(remember: false)
    let sandbox = Portable.temp.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: sandbox) }
    let main = try Workspace.create(at: sandbox)
    try Data().write(to: main)
    try studio.openMain(main, live: false)
    let delegate = FolioDelegate(studio: studio, languagePreferences: prefs)
    defer {
        delegate.selectLanguage(.english)
        NSApp.mainMenu = original
        studio.stop()
    }
    delegate.configureMenu()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: StudioView(studio: studio))
    window.layoutIfNeeded()
    try await waitUntil { studio.editor.textView != nil }
    let editor = studio.editor.textView
    studio.editor.replace(.init(location: 0, length: 0), with: "A bilingual draft 中文")
    // Remove the debounce timer from this test. Save deadlines are tested in AutosaveTests.
    studio.stop()
    let selection = NSRange(location: 2, length: 9)
    editor?.setSelectedRange(selection)
    try check(NSApp.mainMenu?.item(withTitle: "File") != nil, "English menu on launch")
    for (language, label, title) in [(InterfaceLanguage.chinese, "Language", "文件"), (.english, "语言", "File")] {
        let app = NSApp.mainMenu?.items.first?.submenu
        guard let submenu = app?.item(withTitle: label)?.submenu,
              let row = submenu.items.firstIndex(where: { $0.title == language.title }) else {
            throw CheckFailure(message: "Missing language switcher: \(label)")
        }
        submenu.performActionForItem(at: row)
        try await Task.sleep(for: .milliseconds(60))
        try check(NSApp.mainMenu?.item(withTitle: title) != nil, "Menu refreshes without restart")
        try check(InterfaceLanguage.saved(in: AppPreferences(file: settings)) == language, "Language survives relaunch")
        let commands = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
        for name in [L("AI Settings…", "AI 设置…"), L("Build Diagnostics & History", "编译诊断与历史"),
                     L("PowerPoint Sync Mode", "PPT 同步方式"), L("Zoom In", "放大当前区域"),
                     L("Zoom Out", "缩小当前区域"), L("Reset Zoom", "恢复默认字号或适宽")] {
            try check(commands.contains { $0.title == name }, "Missing translated command \(name)")
        }
        try check(L("One", "一") == (language == .chinese ? "一" : "One"), "Language applies to messages")
        try check(SlideFailure.permission.localizedDescription.contains(language == .chinese ? "自动化" : "Automation"),
                  "Errors follow the chosen language")
        try check(studio.editor.textView === editor && editor?.selectedRange() == selection,
                  "The editor and selection survive the language change")
        try check(studio.text == "A bilingual draft 中文" && studio.dirty, "Uncommitted edits are preserved")
    }
    studio.onSelectLanguage?(.chinese)
    try check(NSApp.mainMenu?.item(withTitle: "文件") != nil, "The status bar also switches the menus")
    let reopened = FolioDelegate(studio: Studio(remember: false), languagePreferences: AppPreferences(file: settings))
    reopened.configureMenu()
    try check(NSApp.mainMenu?.item(withTitle: "文件") != nil, "The next launch restores the menu language")
    delegate.selectLanguage(.english)
    editor?.undoManager?.undo()
    try check(studio.text.isEmpty, "Language switching preserves undo history")
    window.orderOut(nil)
}

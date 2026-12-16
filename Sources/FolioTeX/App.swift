import SwiftUI
import AppKit

#if !CHECK
@main
enum ArcTeXApplication {
    @MainActor static func main() {
        do { try Portable.bootstrap() }
        catch {
            let alert = NSAlert()
            alert.messageText = L("Could not open the ArcTeX data folder", "无法打开 ArcTeX 数据文件夹")
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        let application = NSApplication.shared
        let delegate = FolioDelegate()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
#endif

@MainActor
final class FolioDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let studio: Studio
    private let languagePreferences: AppPreferences
    private var window: NSWindow?
    private var requested: URL?
    private var copiedOnExit = false

    init(studio: Studio? = nil, languagePreferences: AppPreferences = .shared) {
        self.languagePreferences = languagePreferences
        InterfaceLanguage.activate(.saved(in: languagePreferences))
        self.studio = studio ?? Studio()
        super.init()
        self.studio.onSelectLanguage = { [weak self] in self?.selectLanguage($0) }
    }

    func selectLanguage(_ language: InterfaceLanguage) {
        guard language != InterfaceLanguage.current else { return }
        languagePreferences.set(language.rawValue, forKey: InterfaceLanguage.key)
        InterfaceLanguage.activate(language)
        configureMenu()
        // Invalidate the labels in place. Recreating the host would discard editor undo history.
        studio.objectWillChange.send()
        studio.refreshErrorMarks()
        if let editor = studio.editor.textView as? EditorTextView {
            editor.refreshFigureRows()
            editor.refreshDiagnostics()
        }
    }

    private func addLanguageMenu(to app: NSMenu) {
        let picker = submenu(L("Language", "语言"), app)
        for language in InterfaceLanguage.allCases {
            let choice = picker.addItem(withTitle: language.title, action: #selector(switchLanguage(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = language.rawValue
            choice.state = language == InterfaceLanguage.current ? .on : .off
        }
    }

    @objc private func switchLanguage(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let language = InterfaceLanguage(rawValue: value) else { return }
        selectLanguage(language)
    }

    func windowDidResignKey(_ notification: Notification) { studio.autosave() }
    func applicationWillResignActive(_ notification: Notification) { studio.autosave() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureMenu()
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: 0, y: 0, width: min(1510, screen.width * 0.94), height: min(990, screen.height * 0.93))
        let window = ZoomWorkspaceWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.studio = studio
        window.title = "ArcTeX"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = CGSize(width: 930, height: 570)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: StudioView(studio: studio))
        window.center()
        window.isRestorable = false
        if let saved = AppPreferences.shared.string(forKey: "ArcTeX.frame") {
            let restored = NSRectFromString(saved)
            if restored.width >= 930, restored.height >= 570, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(restored) }) {
                window.setFrame(restored, display: false)
            }
        }
        self.window = window
        window.makeKeyAndOrderFront(nil)
        if let requested { studio.attempt { try studio.openExternal(requested) } }
        if studio.file.path == "/" { studio.bootstrap() }
        DispatchQueue.main.async { window.makeFirstResponder(self.studio.editor.textView) }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let url = urls.first, url.isFileURL else { return }
        guard !studio.showCloud else {
            studio.cloud.message = L("Finish syncing or close the sync window before opening another project.", "请先完成同步或关闭同步窗口，再打开其他项目。")
            return
        }
        if let window {
            window.makeKeyAndOrderFront(nil)
            studio.attempt { try studio.openExternal(url) }
        } else { requested = url }
    }

    private func canLeave() -> Bool {
        if studio.cloud.busy {
            studio.cloud.message = L("Wait for the current sync to finish before quitting.", "正在同步。请等待操作完成后再退出。")
            return false
        }
        if copiedOnExit { return true }
        window?.makeFirstResponder(nil)
        do { try studio.flush(); return true }
        catch {
            let alert = NSAlert()
            alert.messageText = L("Unsaved Changes", "文件尚未保存")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L("Keep Editing", "返回编辑"))
            alert.addButton(withTitle: L("Save a Copy and Quit", "另存副本并退出"))
            if alert.runModal() == .alertSecondButtonReturn { copiedOnExit = studio.saveCopy() }
            return copiedOnExit
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { canLeave() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard canLeave() else { return .terminateCancel }
        if let frame = window?.frame { AppPreferences.shared.set(NSStringFromRect(frame), forKey: "ArcTeX.frame") }
        studio.stop()
        return .terminateNow
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard studio.main.path != "/" else { return }
        studio.refresh()
        studio.monitor.editorActivated()
        guard !studio.dirty, let content = try? Workspace.read(studio.file),
              !content.utf8.elementsEqual(studio.baseline.utf8) else { return }
        studio.attempt { try studio.reload(); studio.inform(L("Reloaded external changes", "已载入外部修改")) }
    }

    func configureMenu() {
        let bar = NSMenu()
        let app = submenu("ArcTeX", bar)
        item(app, L("About ArcTeX", "关于 ArcTeX"), "", "orderFrontStandardAboutPanel:")
        app.addItem(.separator())
        item(app, L("AI Settings…", "AI 设置…"), ",", "configureAI:", mine: true)
        addLanguageMenu(to: app)
        app.addItem(.separator())
        item(app, L("Hide ArcTeX", "隐藏 ArcTeX"), "h", "hide:")
        item(app, L("Quit ArcTeX", "退出 ArcTeX"), "q", "terminate:")
        let file = submenu(L("File", "文件"), bar)
        item(file, L("New Project…", "新建项目…"), "n", "newProject:", mine: true)
        item(file, L("New File…", "新建文件…"), "N", "newFile:", mine: true)
        item(file, L("Open Project or File…", "打开项目或文件…"), "o", "openFile:", mine: true)
        item(file, L("Overleaf Sync…", "Overleaf 双向同步…"), "O", "syncProject:", mine: true)
        item(file, L("Save", "保存"), "s", "saveFile:", mine: true)
        item(file, L("Save a Copy…", "另存副本…"), "S", "saveCopy:", mine: true)
        file.addItem(.separator())
        item(file, L("Export PDF…", "导出 PDF…"), "E", "exportFile:", mine: true)
        item(file, L("Close Window", "关闭窗口"), "w", "performClose:")
        let edit = submenu(L("Edit", "编辑"), bar)
        item(edit, L("Undo", "撤销"), "z", "undo:")
        item(edit, L("Redo", "重做"), "Z", "redo:")
        edit.addItem(.separator())
        item(edit, L("Cut", "剪切"), "x", "cut:")
        item(edit, L("Copy", "复制"), "c", "copy:")
        item(edit, L("Paste", "粘贴"), "v", "paste:")
        item(edit, L("Select All", "全选"), "a", "selectAll:")
        item(edit, L("Find and Replace", "查找和替换"), "f", "findInSource:", mine: true)
        let paper = submenu(L("Document", "文稿"), bar)
        item(paper, L("Compile Now", "立即编译"), "\r", "compilePaper:", mine: true)
        item(paper, L("Full Compile", "完整编译一次"), "\r", "fullCompile:", mine: true)
        paper.items.last?.keyEquivalentModifierMask = [.command, .shift]
        item(paper, L("Build Diagnostics & History", "编译诊断与历史"), "D", "diagnostics:", mine: true)
        item(paper, L("AI Edit", "AI 编辑"), "k", "showAssistant:", mine: true)
        item(paper, L("Insert or Replace Current PowerPoint Slide", "插入或替换 PowerPoint 当前页"), "P", "insertSlide:", mine: true)
        item(paper, L("Link Figure to PowerPoint…", "将插图链接至 PowerPoint…"), "L", "linkSlide:", mine: true)
        addSyncMenu(to: paper)
        item(paper, L("Insert Image or PowerPoint File…", "从文件插入图片或 PowerPoint…"), "I", "insertAsset:", mine: true)
        item(paper, L("Choose Page from PDF…", "从 PDF 选页…"), "", "insertPDF:", mine: true)
        item(paper, L("Refresh Files", "刷新文件列表"), "r", "refreshFiles:", mine: true)
        let view = submenu(L("View", "显示"), bar)
        item(view, L("Toggle Sidebar", "切换文件栏"), "1", "toggleFiles:", mine: true)
        item(view, L("Toggle Preview", "切换预览栏"), "2", "togglePDF:", mine: true)
        view.addItem(.separator())
        item(view, L("Zoom In", "放大当前区域"), "+", "zoomLarger:", mine: true)
        item(view, L("Zoom Out", "缩小当前区域"), "-", "zoomSmaller:", mine: true)
        item(view, L("Reset Zoom", "恢复默认字号或适宽"), "0", "zoomReset:", mine: true)
        view.addItem(.separator())
        item(view, L("Minimize", "最小化"), "m", "performMiniaturize:")
        item(view, L("Zoom", "缩放窗口"), "", "performZoom:")
        NSApp.mainMenu = bar
    }

    private func addSyncMenu(to paper: NSMenu) {
        let modes = submenu(L("PowerPoint Sync Mode", "PPT 同步方式"), paper)
        modes.delegate = self
        for policy in SlideUpdatePolicy.allCases {
            let entry = modes.addItem(withTitle: policy.title, action: #selector(selectSlidePolicy(_:)), keyEquivalent: "")
            entry.representedObject = policy.rawValue
            entry.target = self
            entry.toolTip = policy.hint
        }
        menuNeedsUpdate(modes)
    }

    private var zoomWindow: ZoomWorkspaceWindow? {
        guard let window, NSApp.keyWindow === window else { return nil }
        return window as? ZoomWorkspaceWindow
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let action = menuItem.action,
           [#selector(zoomLarger(_:)), #selector(zoomSmaller(_:)), #selector(zoomReset(_:))].contains(action) {
            return zoomWindow?.keyboardArea != nil
        }
        return true
    }

    @objc private func zoomLarger(_ sender: Any) { zoomWindow?.zoom(.larger) }
    @objc private func zoomSmaller(_ sender: Any) { zoomWindow?.zoom(.smaller) }
    @objc private func zoomReset(_ sender: Any) { zoomWindow?.zoom(.reset) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let value = studio.monitor.updatePolicy.rawValue
        for item in menu.items {
            guard let raw = item.representedObject as? String else { continue }
            item.state = raw == value ? .on : .off
        }
    }

    @objc private func selectSlidePolicy(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let policy = SlideUpdatePolicy(rawValue: raw) else { return }
        studio.monitor.setUpdatePolicy(policy)
        if let menu = sender.menu { menuNeedsUpdate(menu) }
    }

    private func submenu(_ name: String, _ parent: NSMenu) -> NSMenu {
        let menu = NSMenu(title: name)
        parent.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    private func item(_ menu: NSMenu, _ name: String, _ key: String, _ action: String, mine: Bool = false) {
        let entry = menu.addItem(withTitle: name, action: Selector(action), keyEquivalent: key.lowercased())
        entry.keyEquivalentModifierMask = key.lowercased() == key ? [.command] : [.command, .shift]
        if mine { entry.target = self }
    }

    @objc private func newProject(_ sender: Any) { studio.createProject() }
    @objc private func newFile(_ sender: Any) { studio.addFile() }
    @objc private func openFile(_ sender: Any) { studio.openPanel() }
    @objc private func syncProject(_ sender: Any) { if !studio.importing { studio.showCloud = true } }
    @objc private func saveFile(_ sender: Any) { studio.attempt { try studio.flush(); studio.inform(L("Saved", "已保存")) } }
    @objc private func saveCopy(_ sender: Any) { studio.saveCopy() }
    @objc private func exportFile(_ sender: Any) { studio.exportPDF() }
    @objc private func findInSource(_ sender: Any) { studio.editor.find() }
    @objc private func compilePaper(_ sender: Any) { studio.compile() }
    @objc private func fullCompile(_ sender: Any) { studio.compile(full: true) }
    @objc private func configureAI(_ sender: Any) { studio.showAISettings = true }
    @objc private func diagnostics(_ sender: Any) { studio.toggleDiagnostics() }
    @objc private func showAssistant(_ sender: Any) { studio.toggleAI() }
    @objc private func insertSlide(_ sender: Any) { studio.chooseSlide(quick: true) }
    @objc private func linkSlide(_ sender: Any) { studio.chooseSlide(quick: false, linking: true) }
    @objc private func insertAsset(_ sender: Any) { studio.chooseAsset() }
    @objc private func insertPDF(_ sender: Any) { studio.choosePDF() }
    @objc private func refreshFiles(_ sender: Any) { studio.refresh() }
    @objc private func toggleFiles(_ sender: Any) { studio.sidebar() }
    @objc private func togglePDF(_ sender: Any) { studio.togglePreview() }
}

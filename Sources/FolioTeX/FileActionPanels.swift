import AppKit

/// Relative paths use the directory containing the main document.
enum SidebarPath {
    enum Format { case relative, absolute }

    static func relative(_ url: URL, to root: URL) -> String? {
        let base = root.standardizedFileURL.pathComponents
        let path = url.standardizedFileURL.pathComponents
        guard url.isFileURL, root.isFileURL, path.starts(with: base) else { return nil }
        return path.dropFirst(base.count).joined(separator: "/")
    }

    static func permits(_ url: URL, root: URL, moving item: ProjectItem) -> Bool {
        guard let path = relative(url, to: root), !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
        else { return false }
        return !item.folder || relative(url, to: item.url) == nil
    }

    static func linkCount(_ item: ProjectItem, root: URL, paths: [String], sources: [String] = []) -> Int {
        guard let path = relative(item.url, to: root), !path.isEmpty else { return 0 }
        func affected(_ candidate: String) -> Bool {
            item.folder ? candidate.hasPrefix(path + "/") : candidate == path
        }
        return paths.indices.filter { i in
            affected(paths[i]) || (sources.indices.contains(i) && affected(sources[i]))
        }.count
    }

    static func warning(_ count: Int) -> String {
        count > 0 ? L("\nPowerPoint links to remove: \(count). Cancel to keep them.", "\n将断开 \(count) 个 PPT 图片链接。取消可保留原链接。") : ""
    }

    @MainActor
    static func trashAlert(for item: ProjectItem, links: Int) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("Move “\(item.url.lastPathComponent)” to Trash?", "将「\(item.url.lastPathComponent)」移到废纸篓？")
        let scope = item.folder ? L("The folder and all its contents", "文件夹及其中所有内容") : L("The file", "文件")
        alert.informativeText = L("\(scope) will move to ArcTeX Trash. You can restore the last item from the + menu in the sidebar. Check your LaTeX references afterward.", "\(scope)将移入 ArcTeX 废纸篓。可以从文件栏的「＋」菜单恢复最近移除的一项。请检查文稿中的引用。") + warning(links)
        let cancel = alert.addButton(withTitle: L("Cancel", "取消"))
        alert.addButton(withTitle: L("Move to Trash", "移到废纸篓")).hasDestructiveAction = true
        cancel.keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        return alert
    }
}

enum SidebarName {
    case file, folder, rename(ProjectItem)

    var existing: ProjectItem? {
        if case .rename(let item) = self { return item }
        return nil
    }

    var title: String {
        switch self {
        case .file: return L("New File", "新建文件")
        case .folder: return L("New Folder", "新建文件夹")
        case .rename: return L("Rename", "重命名")
        }
    }

    var initial: String {
        switch self {
        case .file: return "chapter.tex"
        case .folder: return L("Untitled Folder", "未命名文件夹")
        case .rename(let item): return item.url.lastPathComponent
        }
    }

    private var suffix: String {
        switch self {
        case .file: return "tex"
        case .folder: return ""
        case .rename(let item): return item.folder ? "" : item.url.pathExtension
        }
    }

    var selection: NSRange {
        let stem = suffix.isEmpty ? initial : (initial as NSString).deletingPathExtension
        return NSRange(location: 0, length: stem.utf16.count)
    }

    func completed(_ value: String) -> String? {
        guard !value.isEmpty, value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.hasPrefix("."), !value.hasSuffix("."), !value.contains("/"), !value.contains(":"),
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let name = suffix.isEmpty || !(value as NSString).pathExtension.isEmpty ? value : value + "." + suffix
        return name.utf8.count <= 255 ? name : nil
    }
}

@MainActor
final class SidebarNamePanel: NSObject, NSTextFieldDelegate {
    let field: NSTextField
    let alert = NSAlert()
    private let kind: SidebarName

    init(kind: SidebarName, location: String, links: Int) {
        self.kind = kind
        field = NSTextField(string: kind.initial)
        super.init()
        alert.messageText = kind.title
        let hint: String
        switch kind {
        case .file: hint = L("Enter a file name. ArcTeX adds .tex unless you specify an extension such as .bib, .sty or .cls.", "输入文件名，默认使用 .tex。也可填写 .bib、.sty、.cls 等后缀。")
        case .folder: hint = L("Enter a folder name.", "请输入文件夹名称。")
        case .rename(let item):
            if !item.folder && item.url.pathExtension.lowercased() == "pdf" {
                hint = L("ArcTeX updates direct LaTeX references and keeps PowerPoint links and crop settings.",
                         "自动更新 LaTeX 中的直接引用，保留 PPT 链接和裁切范围。")
            } else {
                hint = L("Check your LaTeX references after renaming.", "改名后请核对 LaTeX 中的引用。") + SidebarPath.warning(links)
            }
        }
        alert.informativeText = L("In \(location)\n\(hint)", "位置  \(location)\n\(hint)")
        field.frame.size = NSSize(width: 310, height: 25)
        field.usesSingleLineMode = true
        field.setAccessibilityLabel(kind.existing?.folder == true ? L("Folder name", "文件夹名称") : L("Name", "名称"))
        field.delegate = self
        alert.accessoryView = field
        alert.addButton(withTitle: kind.existing == nil ? L("Create", "创建") : L("Rename", "重命名")).keyEquivalent = "\r"
        alert.addButton(withTitle: L("Cancel", "取消")).keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        validate()
    }

    func controlTextDidChange(_ obj: Notification) { validate() }

    private func validate() {
        let name = kind.completed(field.stringValue)
        alert.buttons[0].isEnabled = name != nil && name != kind.existing?.url.lastPathComponent
    }

    func run() -> String? {
        alert.window.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.setSelectedRange(kind.selection)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return kind.completed(field.stringValue)
    }
}

@MainActor
private final class SidebarMovePanel: NSObject, NSOpenSavePanelDelegate {
    private let root: URL
    private let item: ProjectItem

    init(root: URL, item: ProjectItem) {
        self.root = root
        self.item = item
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        SidebarPath.permits(url, root: root, moving: item)
    }

    func run() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.directoryURL = root
        panel.prompt = L("Move Here", "移到此处")
        panel.message = L("Choose a folder in this project. Check your LaTeX references after moving.", "选择项目内的目标文件夹。移动后请核对 LaTeX 中的引用。")
        panel.delegate = self
        defer { panel.delegate = nil }
        guard panel.runModal() == .OK, let destination = panel.url,
              SidebarPath.permits(destination, root: root, moving: item) else { return nil }
        return destination
    }
}

extension Studio {
    private func linkedImages(_ item: ProjectItem, deleting: Bool = false) -> Int {
        let links = monitor.links
        return SidebarPath.linkCount(item, root: root, paths: links.map(\.path),
                                     sources: deleting ? links.map(\.source) : [])
    }

    func promptName(_ kind: SidebarName, in folder: URL) {
        guard let relative = SidebarPath.relative(folder, to: root) else { return }
        let location = relative.isEmpty ? root.lastPathComponent : relative
        let links = kind.existing.map { linkedImages($0) } ?? 0
        let prompt = SidebarNamePanel(kind: kind, location: location, links: links)
        guard let value = withExtendedLifetime(prompt, { prompt.run() }) else { return }
        attempt {
            try Portable.requireLocal(folder)
            try Portable.requireLocal(folder.appendingPathComponent(value))
            switch kind {
            case .file: try createProjectFile(value, in: folder)
            case .folder: try createProjectFolder(value, in: folder)
            case .rename(let item): try renameItem(item, to: value)
            }
        }
    }

    func promptMove(_ item: ProjectItem) {
        let chooser = SidebarMovePanel(root: root, item: item)
        guard item.url != main, let destination = withExtendedLifetime(chooser, { chooser.run() }),
              destination.standardizedFileURL.path != item.url.deletingLastPathComponent().standardizedFileURL.path
        else { return }
        let links = linkedImages(item)
        if links > 0 {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("Move “\(item.url.lastPathComponent)” to “\(destination.lastPathComponent)”?", "将「\(item.url.lastPathComponent)」移到「\(destination.lastPathComponent)」？")
            alert.informativeText = L("Check your LaTeX references after moving.", "移动后请核对 LaTeX 中的引用。") + SidebarPath.warning(links)
            alert.addButton(withTitle: L("Cancel", "取消"))
            alert.addButton(withTitle: L("Move and Unlink", "移动并断开链接"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        attempt {
            try Portable.requireLocal(item.url)
            try Portable.requireLocal(destination)
            try moveItem(item, into: destination)
        }
    }

    func confirmTrash(_ item: ProjectItem) {
        guard item.url != main,
              SidebarPath.trashAlert(for: item, links: linkedImages(item, deleting: true)).runModal() == .alertSecondButtonReturn
        else { return }
        attempt {
            try Portable.requireLocal(item.url)
            try trashItem(item)
        }
    }

    func copyItemPath(_ item: ProjectItem, format: SidebarPath.Format = .relative, to board: NSPasteboard = .general) {
        guard let relative = SidebarPath.relative(item.url, to: root) else { return }
        let path = format == .absolute ? item.url.standardizedFileURL.path : relative
        board.clearContents()
        if board.setString(path, forType: .string) {
            inform(format == .absolute ? L("Copied absolute path", "已复制绝对路径") : L("Copied \(path)", "已复制 \(path)"))
        } else { problem = L("Couldn’t copy the path. Try again.", "无法写入剪贴板，请重试。") }
    }
}

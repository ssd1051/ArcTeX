import AppKit
import PDFKit
import UniformTypeIdentifiers

extension Studio {
    var defaultPanelFolder: URL {
        let examples = Portable.support.appendingPathComponent("Examples", isDirectory: true)
        guard root.path == "/" || root.pathComponents.starts(with: examples.pathComponents) else { return root }
        let files = FileManager.default
        return files.urls(for: .documentDirectory, in: .userDomainMask).first ?? files.homeDirectoryForCurrentUser
    }

    func openExternal(_ url: URL) throws {
        let requested = url.standardizedFileURL
        try Portable.requireLocal(requested)
        let entry = try Workspace.entry(for: requested)
        try Portable.requireLocal(entry)
        let alert = NSAlert()
        alert.messageText = L("Do you trust this project?", "是否信任并编译这个项目？")
        alert.informativeText = entry.deletingLastPathComponent().path + L("\n\nTeX can read local files. If you’re unsure about the source, choose Edit Only and review the project before compiling.", "\n\nTeX 可以读取本地文件。来源不明的项目建议仅编辑，检查后再手动编译。")
        alert.addButton(withTitle: L("Open and Compile", "打开并编译"))
        alert.addButton(withTitle: L("Edit Only", "仅编辑"))
        alert.addButton(withTitle: L("Cancel", "取消"))
        let choice = alert.runModal()
        guard choice != .alertThirdButtonReturn else { return }
        try openMain(entry, active: requested, live: choice == .alertFirstButtonReturn)
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.directoryURL = defaultPanelFolder
        panel.canCreateDirectories = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = L("Open", "打开")
        panel.message = L("Choose a project folder or a .tex file.", "选择论文文件夹或 .tex 文件")
        if panel.runModal() == .OK, let url = panel.url { attempt { try openExternal(url) } }
    }

    func createProject() {
        let panel = NSSavePanel()
        panel.directoryURL = defaultPanelFolder
        panel.canCreateDirectories = false
        panel.nameFieldStringValue = L("My Paper", "我的论文")
        panel.title = L("Create Project Folder", "创建论文文件夹")
        panel.prompt = L("New Project", "新建项目")
        panel.message = L("ArcTeX will create a new folder with a starter main.tex file.", "将在新文件夹中创建 main.tex 示例文稿。")
        if panel.runModal() == .OK, let url = panel.url {
            attempt {
                try Portable.requireLocal(url)
                try flush()
                try open(Workspace.create(at: url))
            }
        }
    }

    func addFile(in folder: URL? = nil) {
        promptName(.file, in: folder ?? root)
    }

    func show(_ item: ProjectItem) {
        if item.folder { toggleFolder(item.url); return }
        if Workspace.editable.contains(item.url.pathExtension.lowercased()) {
            attempt {
                try select(item.url)
                closeAssetPreview()
                preferZoom(.source)
            }
        } else if Workspace.assets.contains(item.url.pathExtension.lowercased()) {
            previewAsset(item.url)
        } else { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    }

    func exportPDF() {
        guard let data else { return }
        let panel = NSSavePanel()
        panel.directoryURL = defaultPanelFolder
        panel.canCreateDirectories = false
        panel.nameFieldStringValue = main.deletingPathExtension().lastPathComponent + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.title = L("Export PDF", "导出 PDF")
        panel.message = buildError || previewStale || compiling ? L("This will export the last successful build.", "将导出上次成功编译的版本。") : L("Save the preview as a PDF.", "将预览保存为 PDF")
        if panel.runModal() == .OK, let url = panel.url {
            attempt {
                try Portable.requireLocal(url)
                try data.write(to: url, options: .atomic)
                inform(L("PDF exported", "PDF 已导出"))
            }
        }
    }

    @discardableResult func saveCopy() -> Bool {
        let panel = NSSavePanel()
        panel.directoryURL = defaultPanelFolder
        panel.canCreateDirectories = false
        panel.nameFieldStringValue = L("Backup-", "备份-") + file.lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try Portable.requireLocal(url)
            try Data(text.utf8).write(to: url, options: .atomic)
            inform(L("Copy saved", "已保存副本"))
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func confirmReload() {
        if dirty {
            let alert = NSAlert()
            alert.messageText = L("Reload from disk?", "从磁盘重新载入？")
            alert.informativeText = L("You’ll lose unsaved changes to this file.", "将放弃未能保存的本地修改。")
            alert.addButton(withTitle: L("Cancel", "取消"))
            alert.addButton(withTitle: L("Reload", "重新载入"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        attempt { try reload() }
    }

    func choosePDF() {
        let edit = target
        showSlides = false
        let panel = NSOpenPanel()
        panel.directoryURL = defaultPanelFolder
        panel.canCreateDirectories = false
        panel.allowedContentTypes = [.pdf]
        panel.prompt = L("Choose PDF", "选择 PDF")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let doc = PDFDocument(data: bytes), !doc.isLocked, doc.pageCount > 0 else { throw SlideFailure.invalidPage }
            let page = doc.pageCount > 1 ? askPage(doc.pageCount) : 1
            guard let page else { return }
            try Portable.requireLocal(root)
            try insertFigure(Slides.extract(bytes, page: page), at: edit)
        }
    }

    private func askPage(_ count: Int) -> Int? {
        let alert = NSAlert()
        alert.messageText = L("Which PDF page would you like to insert?", "选择插入的 PDF 页码")
        alert.informativeText = L("Enter a page number from 1 to \(count).", "页码范围为 1 至 \(count)。")
        let field = NSTextField(string: "1")
        field.frame.size = CGSize(width: 150, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: L("Insert", "插入"))
        alert.addButton(withTitle: L("Cancel", "取消"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return Int(field.stringValue) ?? 0
    }
}

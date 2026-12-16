import AppKit

struct ProjectTrashRecord {
    let original: ProjectItem
    let location: URL
    let detached: [FigureLink]
}

extension Studio {
    var lastTrashed: URL? { lastRemoval?.location }

    private func beginFileAction() throws -> ProjectFiles {
        guard root.path != "/", !cloud.busy, !showCloud, !importing, !slideQuerying,
              deckRequest == nil, openingFigure == nil, editor.textView?.hasMarkedText() != true else {
            throw UserIssue(L("Finish typing, syncing or inserting a figure first.", "请先完成输入、同步或插图操作。"))
        }
        try Portable.requireLocal(root)
        try flush()
        return ProjectFiles(root: root, trashHandler: Portable.recoverableTrash)
    }

    func createProjectFile(_ name: String, in folder: URL) throws {
        let target = try beginFileAction().createFile(name, in: folder)
        try revealFile(target)
        try select(target)
        inform(L("Created \(target.lastPathComponent)", "已新建 \(target.lastPathComponent)"))
    }

    func createProjectFolder(_ name: String, in folder: URL) throws {
        let result = try beginFileAction().createFolder(name, in: folder)
        try revealFile(result)
        inform(L("Created folder \(name)", "已新建文件夹 \(name)"))
    }

    func duplicateItem(_ item: ProjectItem) throws {
        let copy = try beginFileAction().duplicate(item)
        try revealFile(copy)
        inform(L("Created \(copy.lastPathComponent)", "已创建 \(copy.lastPathComponent)"))
    }

    func renameItem(_ item: ProjectItem, to name: String) throws {
        if item.url == main && (name as NSString).pathExtension.lowercased() != "tex" {
            throw UserIssue(L("Keep the .tex extension on the main file.", "主文稿必须保留 .tex 后缀。"))
        }
        if !item.folder, !["tex","ltx"].contains((name as NSString).pathExtension.lowercased()),
           monitor.links.contains(where: { $0.source == SidebarPath.relative(item.url,to:root) }) {
            throw UserIssue(L("This file has linked PowerPoint figures. Keep its .tex or .ltx extension.", "这份文稿有关联的 PowerPoint 图片，请保留 .tex 或 .ltx 后缀。"))
        }
        let files = try beginFileAction()
        let plan: PDFRenamePlan?
        if !item.folder, item.url.pathExtension.lowercased() == "pdf", item.url.lastPathComponent != name {
            let new = item.url.deletingLastPathComponent().appendingPathComponent(name,isDirectory:false)
            let linked = monitor.links.contains { $0.path == SidebarPath.relative(item.url,to:root) }
            plan = try PDFRenamePlan(main:main,from:item.url,to:new,active:file,baseline:baseline,linked:linked)
        } else { plan = nil }
        let next = try files.rename(item, to:name)
        try finishMove(item, to:next, references:plan) {
            _ = try files.rename(ProjectItem(url:next,folder:item.folder,depth:item.depth),to:item.url.lastPathComponent)
        }
    }

    func moveItem(_ item: ProjectItem, into folder: URL) throws {
        guard !includes(main, in: item) else { throw UserIssue(L("Set another file in the project root as the main file first.", "请先将其他根目录文稿设为主文件。")) }
        let files = try beginFileAction()
        let next = try files.move(item, into:folder)
        try finishMove(item, to:next) {
            _ = try files.move(ProjectItem(url:next,folder:item.folder,depth:item.depth),into:item.url.deletingLastPathComponent())
        }
    }

    private func finishMove(_ item: ProjectItem, to next: URL, references:PDFRenamePlan? = nil, undo: () throws -> Void) throws {
        guard item.url.path != next.path else { return }
        let commitLinks = { _ = try self.monitor.adjustProjectLinks(item,root:self.root,destination:next) }
        do {
            if let references { try references.apply(then:commitLinks) }
            else { try commitLinks() }
        } catch {
            let reason = error.localizedDescription
            do { try undo() }
            catch {
                let location = SidebarPath.relative(next, to: root) ?? next.lastPathComponent
                throw UserIssue(reason + L("\nCould not restore the original name. The file is at \(location).",
                                           "\n原文件名恢复失败，文件位于 \(location)。"))
            }
            throw error
        }
        if let change = references?.changes.first(where: { $0.file == file }) {
            let mapped = change.mapped(selection)
            resetAI()
            text = change.after
            baseline = change.after
            selection = mapped
            headings = Workspace.outline(text)
        }
        followAssetMove(item,to:next)
        let active = includes(file, in:item)
        let renamedMain = main == item.url
        let relative = file.pathComponents.dropFirst(item.url.pathComponents.count)
        if renamedMain {
            main = next
            previewFile = nil
            if remember { AppPreferences.shared.set(next.path,forKey:"mainFile") }
        }
        if active {
            file = relative.reduce(next) { $0.appendingPathComponent($1) }
            resetAI()
        }
        if previewFile.map({ includes($0,in:item) }) == true { previewFile = nil }
        try revealFile(active ? file : next)
        projectDidChange()
        if let count = references?.count {
            let updated = L(count == 1 ? "Renamed PDF and updated one LaTeX reference." : "Renamed PDF and updated \(count) LaTeX references.",
                            "已改名，已同步 \(count) 处 LaTeX 引用")
            inform(count == 0 ? L("Renamed PDF. No direct references found.", "PDF 已改名，未找到可直接更新的引用") : updated)
            return
        }
        inform(renamedMain ? L("Main file renamed. The old PDF is still in place. Review the file list before syncing.", "已更新主文稿。旧 PDF 保留在原处，同步前请核对文件列表。") : L("Path updated. Check your LaTeX references.", "已更新路径，请核对 LaTeX 引用"))
    }

    func trashItem(_ item: ProjectItem) throws {
        guard !includes(main,in:item) else { throw UserIssue(L("Set another file in the project root as the main file first.", "请先将另一个根目录文稿设为主文件。")) }
        let files = try beginFileAction()
        let active = includes(file,in:item)
        let fallback = active ? try Workspace.read(main) : nil
        guard let url = try files.trash(item) else { throw UserIssue(L("Couldn’t move this item.", "未能移动文件。")) }
        let detached: [FigureLink]
        do { detached = try monitor.adjustProjectLinks(item, root:root, destination:nil) }
        catch { try Portable.restoreTrashed(url, to: item.url); throw error }
        if let current = assetPreview, includes(current.url, in: item) { closeAssetPreview() }
        lastRemoval = ProjectTrashRecord(original:item,location:url,detached:detached)
        if let fallback { load(main,fallback) }
        let output = previewFile.map { includes($0,in:item) } == true
        if output { previewFile = nil }
        refresh()
        if !output { projectDidChange() }
        inform(L("Moved to ArcTeX Trash. Use the + menu to restore it.", "已移到 ArcTeX 废纸篓，可从「＋」菜单恢复"))
    }

    func restoreLastTrash() throws {
        guard let record = lastRemoval, SidebarPath.relative(record.original.url,to:root) != nil else { return }
        _ = try beginFileAction()
        try Portable.restoreTrashed(record.location, to: record.original.url)
        lastRemoval = nil
        try revealFile(record.original.url)
        projectDidChange()
        try monitor.restoreProjectLinks(record.detached)
        inform(L("Restored \(record.original.url.lastPathComponent)", "已恢复 \(record.original.url.lastPathComponent)"))
    }

    func showProjectTrash() {
        attempt {
            let trash = try Portable.trashDirectory(for: root)
            guard NSWorkspace.shared.open(trash) else {
                throw UserIssue(L("Couldn’t open ArcTeX Trash in Finder.", "无法在访达中打开 ArcTeX 废纸篓。"))
            }
        }
    }

    private func includes(_ url: URL, in item: ProjectItem) -> Bool {
        item.url.path == url.path || (item.folder && url.pathComponents.starts(with:item.url.pathComponents))
    }

    private func revealFile(_ url: URL) throws {
        let previouslyOpen = Set(items.filter { $0.folder && !collapsed.contains($0.url) }.map(\.url))
        let ancestors = url.pathComponents.dropFirst(root.pathComponents.count).dropLast()
        let expanded = ancestors.reduce((root,previouslyOpen)) { result, part in
            let folder = result.0.appendingPathComponent(part,isDirectory:true)
            return (folder,result.1.union([folder]))
        }.1
        items = try Workspace.tree(root, expanded:expanded)
        collapsed = Set(items.filter { $0.folder && !expanded.contains($0.url) }.map(\.url))
    }

    private func projectDidChange() {
        beginSourceChange()
        navigationJob?.cancel()
        revision = UUID()
        changeJob?.cancel()
        buildJob?.cancel()
        compiling = false
        clearLocalPreview()
        compiledSources = [:]
        syncIndex = nil
        previewStale = true
        if autoCompile { compile() }
    }
}

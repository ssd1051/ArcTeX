import Foundation

func runProjectFilesTests() throws {
    let fm = FileManager.default
    let fixtures = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        .appendingPathComponent("Build/ProjectFiles-\(UUID())", isDirectory: true)
    let root = fixtures.appendingPathComponent("论文", isDirectory: true)
    let recovery = fixtures.appendingPathComponent("Recovery", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: fixtures) }
    try fm.createDirectory(at: recovery, withIntermediateDirectories: false)
    let files = ProjectFiles(root: root) { url in
        let destination = recovery.appendingPathComponent(url.lastPathComponent)
        try fm.moveItem(at: url, to: destination)
        return destination
    }
    try projectFileLifecycle(files, root, recovery)
    try projectFileSafety(files, root, recovery)
}

private func fileNode(_ url: URL, folder: Bool = false) -> ProjectItem {
    ProjectItem(url: url, folder: folder, depth: 0)
}

private func projectFileLifecycle(_ files: ProjectFiles, _ root: URL, _ recovery: URL) throws {
    let source = try files.createFolder("章节 01", in: root)
    let file = try files.createFile("introduction.tex", in: source)
    let text = "中文正文 🪐"
    try Workspace.save(text, to: file, baseline: "")
    let same = try files.rename(fileNode(file), to: "introduction.tex")
    try check(same == file, "原名是无操作")
    let renamed = try files.rename(fileNode(file), to: "Introduction.tex")
    try check(try FileManager.default.contentsOfDirectory(atPath: source.path).contains("Introduction.tex"),
              "支持仅大小写变化")
    let copy = try files.duplicate(fileNode(renamed))
    let another = try files.duplicate(fileNode(renamed))
    try check(copy != another && copy.pathExtension == "tex", "连续创建副本不覆盖且保留后缀")
    try Workspace.save("新内容", to: copy, baseline: text)
    try check(try Workspace.read(renamed) == text, "副本和原件独立")
    let part = try files.rename(fileNode(source, folder: true), to: "方法")
    let folderCopy = try files.duplicate(fileNode(part, folder: true))
    try check(try Workspace.read(folderCopy.appendingPathComponent("Introduction.tex")) == text, "复制整个目录")
    let moved = try files.move(fileNode(part.appendingPathComponent("Introduction.tex")), into: root)
    try check(try Workspace.read(moved) == text && moved.deletingLastPathComponent() == root, "移动文稿")
    let destination = try files.createFolder("附录", in: root)
    let nested = try files.move(fileNode(part, folder: true), into: destination)
    try check(try Workspace.read(nested.appendingPathComponent(copy.lastPathComponent)) == "新内容", "移动目录")
    let deleted = try files.trash(fileNode(moved))
    try check(try Workspace.read(recovery.appendingPathComponent("Introduction.tex")) == text &&
        deleted?.lastPathComponent == "Introduction.tex", "删除仅移动至可恢复位置")
    let removedDirectory = try files.trash(fileNode(nested, folder: true))
    try check(removedDirectory?.lastPathComponent == "方法", "目录也可恢复")
    let extra = try files.createFile("symbols.def", in: root)
    try check(try Workspace.tree(root).contains { $0.url == extra }, "扩展的 LaTeX 文件类型在文件栏可见")
    let image = root.appendingPathComponent("image.pdf")
    try Data([0, 2, 4]).write(to: image)
    let renamedImage = try files.rename(fileNode(image), to: "图 03.PDF")
    let imageCopy = try files.duplicate(fileNode(renamedImage))
    try check(try Data(contentsOf: imageCopy) == Data([0, 2, 4]), "复制图片保持原字节")
}

private func projectFileSafety(_ files: ProjectFiles, _ root: URL, _ outside: URL) throws {
    let fm = FileManager.default
    let doc = try files.createFile("keep.tex", in: root)
    let backup = try files.createFile("another.tex", in: root)
    for bad in ["", ".", "..", ".hidden", "x/y", "../escape", "a:b", "a\\b", " new", "new ", "bad\nname"] {
        try expectFailure { _ = try files.createFolder(bad, in: root) }
    }
    for bad in ["../bad.tex", ".hidden.tex", "new.tex ", "dir:bad.tex", "test\\chapter.tex"] {
        try expectFailure { _ = try files.rename(fileNode(doc), to: bad) }
    }
    for bad in ["file.exe", "image.png", "untitled", "keep.tex", "part/\u{0}.tex"] {
        try expectFailure { _ = try files.createFile(bad, in: root) }
    }
    try expectFailure { _ = try files.createFolder("Build", in: root) }
    try expectFailure { _ = try files.createFolder("keep.tex", in: root) }
    try expectFailure { _ = try files.rename(fileNode(backup), to: doc.lastPathComponent) }
    try expectFailure { _ = try files.rename(fileNode(doc), to: "new.png") }
    try expectFailure { _ = try files.trash(fileNode(root, folder: true)) }
    try expectFailure { _ = try files.trash(fileNode(doc, folder: true)) }
    try expectFailure { _ = try ProjectFiles(root: root).trash(fileNode(doc)) }
    try expectFailure { _ = try files.createFile("outside.tex", in: outside) }
    try expectFailure { _ = try files.move(fileNode(doc), into: outside) }
    try expectFailure { _ = try files.trash(fileNode(outside.appendingPathComponent("Introduction.tex"))) }
    let folder = try files.createFolder("data", in: root)
    let nested = try files.createFolder("nested", in: folder)
    _ = try files.createFile("keep.tex", in: nested)
    try expectFailure { _ = try files.move(fileNode(doc), into: nested) }
    try expectFailure { _ = try files.move(fileNode(folder, folder: true), into: nested) }
    let link = folder.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: link, withDestinationURL: outside)
    try expectFailure { _ = try files.createFile("evil.tex", in: link) }
    try expectFailure { _ = try files.rename(fileNode(link.appendingPathComponent("Introduction.tex")), to: "new.tex") }
    try expectFailure { _ = try files.duplicate(fileNode(folder, folder: true)) }
    let fileLink = root.appendingPathComponent("linked.tex")
    try fm.createSymbolicLink(at: fileLink, withDestinationURL: doc)
    try expectFailure { _ = try files.trash(fileNode(fileLink)) }
    try expectFailure { _ = try files.duplicate(fileNode(fileLink)) }
    try expectFailure { _ = try files.rename(fileNode(doc), to: "linked.tex") }
    try check(fm.fileExists(atPath: doc.path) && fm.fileExists(atPath: backup.path), "失败后原件均保留")
    try check(!fm.fileExists(atPath: outside.appendingPathComponent("evil.tex").path), "禁止符号链接逃逸")
}

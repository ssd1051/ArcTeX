import Darwin
import Foundation

/// File-tree operations are the only caller. A path typed into the editor
/// always remains a choice of resource and never changes the filesystem.
enum PDFName {
    static func complete(_ stem: String, for file:URL) -> String? {
        let suffix = file.pathExtension
        guard suffix.lowercased() == "pdf", !stem.isEmpty, !stem.hasSuffix("."),
              stem == stem.trimmingCharacters(in:.whitespacesAndNewlines), !stem.contains("/") else { return nil }
        let name = stem.lowercased().hasSuffix(".pdf") ? stem : stem + "." + suffix
        guard name.utf8.count <= 255, FigureEdit.isNativePath(name) else { return nil }
        return name
    }
}

struct PDFRenamePlan {
    struct Change {
        let file: URL
        let before: String
        let after: String
        let patches: [FigurePatch]

        func mapped(_ selection: NSRange) -> NSRange {
            func map(_ offset:Int) -> Int {
                var delta = 0
                for edit in patches {
                    if offset <= edit.range.location { break }
                    if offset < NSMaxRange(edit.range) {
                        return edit.range.location + delta + min(offset - edit.range.location, edit.replacement.utf16.count)
                    }
                    delta += edit.replacement.utf16.count - edit.range.length
                }
                return offset + delta
            }
            guard Range(selection,in:before) != nil else { return NSRange(location:0,length:0) }
            let start = map(selection.location)
            let result = NSRange(location:start, length:map(NSMaxRange(selection))-start)
            return Range(result,in:after) != nil ? result : (after as NSString).rangeOfComposedCharacterSequences(for:result)
        }
    }

    let changes: [Change]
    var count: Int { changes.reduce(0) { $0 + $1.patches.count } }

    init(main:URL, from current:URL, to next:URL, active:URL, baseline:String, linked:Bool = false) throws {
        let root = main.deletingLastPathComponent()
        try Portable.requireLocal(root)
        try Portable.requireLocal(main)
        try Portable.requireLocal(current)
        try Portable.requireLocal(next)
        guard current.deletingLastPathComponent() == next.deletingLastPathComponent(),
              current.pathComponents.starts(with:root.pathComponents), current.pathExtension.lowercased() == "pdf",
              PDFName.complete(next.lastPathComponent,for:current) == next.lastPathComponent else {
            throw UserIssue(L("Use a valid PDF name with letters, numbers, spaces, periods, underscores or hyphens.", "请使用有效的 PDF 文件名，可包含中文、字母、数字、空格、点、下划线和连字符。"))
        }
        let old = current.pathComponents.dropFirst(root.pathComponents.count).joined(separator:"/")
        let new = next.pathComponents.dropFirst(root.pathComponents.count).joined(separator:"/")
        let mainText = try Workspace.read(main)
        let documents = try Workspace.tree(root).filter { !$0.folder && ["tex","ltx"].contains($0.url.pathExtension.lowercased()) }
        changes = try documents.compactMap { item in
            let url = item.url
            try Portable.requireLocal(url)
            let text = try url == main ? mainText : Workspace.read(url)
            if url == active && !text.utf8.elementsEqual(baseline.utf8) {
                throw UserIssue(L("The current file changed on disk. Reload it before renaming the PDF.", "当前文件已有外部修改。请先重新载入，再重命名。"))
            }
            guard text.contains(current.deletingPathExtension().lastPathComponent) else { return nil }
            let matches = try PDFReferenceRename.rewrite(text,from:old,to:new,mainText:mainText,root:root,file:url)
            // Linked figures use the canonical path as the identity for Edit and live updates.
            let patches = linked ? matches.map { FigurePatch(range:$0.range,replacement:new,isReplacement:true) } : matches
            guard !patches.isEmpty else { return nil }
            try Self.checkWritable(url)
            let result = NSMutableString(string:text)
            for patch in patches.reversed() { result.replaceCharacters(in:patch.range,with:patch.replacement) }
            return Change(file:url,before:text,after:result as String,patches:patches)
        }
    }

    private static func checkWritable(_ url:URL) throws {
        var info = stat()
        try Portable.requireLocal(url)
        guard lstat(url.path,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_mode & 0o222 != 0, FileManager.default.isWritableFile(atPath:url.path) else {
            throw UserIssue(L("Could not safely update references in \(url.lastPathComponent). Check file links and write permissions.", "无法安全更新 \(url.lastPathComponent) 的引用。请先检查文件链接和写入权限。"))
        }
    }

    /// Commit link metadata last. If the commit or any source write fails, only
    /// undo our own writes, checking for newer edits before every rollback.
    func apply(then commit:() throws -> Void) throws {
        var completed = 0
        do {
            for change in changes {
                try Self.checkWritable(change.file)
                try Workspace.save(change.after,to:change.file,baseline:change.before)
                completed += 1
            }
            try commit()
        } catch {
            var blocked: [String] = []
            for change in changes.prefix(completed).reversed() {
                do { try Workspace.save(change.before,to:change.file,baseline:change.after) }
                catch { blocked.append(change.file.lastPathComponent) }
            }
            if !blocked.isEmpty {
                let message = L("Rename failed. Check references in these files, which could not be restored safely.",
                                "重命名失败。以下文件无法安全还原，请核对其中的引用。")
                throw UserIssue(message + "\n" + blocked.joined(separator: "\n"))
            }
            throw error
        }
    }
}

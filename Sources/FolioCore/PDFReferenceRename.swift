import Darwin
import Foundation

/// Locate literal image paths in the source snapshot. All offsets are UTF-16,
/// sorted by source order. The caller is responsible for committing the edits.
enum PDFReferenceRename {
    static func rewrite(_ text: String, from old: String, to new: String,
                        mainText: String, root: URL, file: URL) throws -> [FigurePatch] {
        let target = try RenameTarget(root: root, old: old, new: new)
        let base = root.pathComponents
        guard file.isFileURL, [nil, "", "localhost"].contains(file.host), !file.pathComponents.contains(".."),
              file.pathComponents.starts(with: base), file.pathComponents.count > base.count else {
            throw UserIssue(L("Only LaTeX files in this project can be updated.", "仅能更新项目中的 LaTeX 文件。"))
        }
        guard !old.utf8.elementsEqual(new.utf8),
              text.contains(#"\includegraphics"#) || text.contains(#"\includepdf"#) else { return [] }
        let relative = file.pathComponents.dropFirst(base.count).joined(separator: "/")
        let inherited = mainText.utf8.elementsEqual(text.utf8) || !mainText.contains(#"\graphicspath"#)
            ? [] : try RenameDirectives(mainText).inherited(by: relative)
        var patches = [FigurePatch]()
        try RenameDirectives(text).walk(initial: inherited) { name, value, range, paths in
            guard name == "includegraphics" || name == "includepdf",
                  let replacement = target.replacement(for: value, paths: paths) else { return }
            patches.append(FigurePatch(range: NSRange(range), replacement: replacement, isReplacement: true))
        }
        return patches
    }
}

private struct RenameTarget {
    let root: URL
    let old: String
    let new: String
    private static let otherExtensions = ["", ".png", ".jpg", ".jpeg", ".eps", ".mps", ".svg",
                                          ".PNG", ".JPG", ".JPEG", ".EPS"]

    init(root: URL, old: String, new: String) throws {
        guard root.isFileURL, [nil, "", "localhost"].contains(root.host), !root.path.utf8.contains(0),
              !root.pathComponents.contains(".."),
              Self.valid(old), Self.valid(new),
              (old as NSString).deletingLastPathComponent == (new as NSString).deletingLastPathComponent else {
            throw UserIssue(L("Use a PDF name in the same folder. Avoid special characters and consecutive spaces.", "请使用同一文件夹内可直接写入 LaTeX 的 PDF 文件名，避免特殊字符或连续空格。"))
        }
        self.root = root
        self.old = old
        self.new = new
        guard let original = try attributes(old), original.st_mode & S_IFMT == S_IFREG else {
            throw UserIssue(L("The PDF has moved or is not a regular file. Refresh the project and try again.", "原 PDF 已移动或不是普通文件，请刷新项目后重试。"))
        }
        if let existing = try attributes(new) {
            guard existing.st_ino == original.st_ino && existing.st_dev == original.st_dev else {
                throw UserIssue(L("A PDF with this name already exists in the folder. Choose a different name.", "该文件夹已有同名 PDF，请选择其他名称。"))
            }
        }
    }

    private static func valid(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".pdf") && FigureEdit.isNativePath(path) &&
            path.split(separator: "/").allSatisfy { $0.utf8.count <= 255 }
    }

    // Refuse symbolic links at every level. Unknown entries are never treated
    // as evidence that a shorter reference can safely skip this directory.
    private func attributes(_ relative: String) throws -> stat? {
        var path = root.path
        let parts = relative.split(separator: "/")
        var info = stat()
        for (index, part) in parts.enumerated() {
            path += "/" + part
            if lstat(path, &info) != 0 {
                if errno == ENOENT { return nil }
                throw UserIssue(L("Could not access the figure path.", "图片路径不可访问。"))
            }
            guard info.st_mode & S_IFMT != S_IFLNK,
                  index + 1 == parts.count || info.st_mode & S_IFMT == S_IFDIR else {
                throw UserIssue(L("The figure path cannot pass through a symbolic link or a file.", "图片路径不能经过符号链接或文件。"))
            }
        }
        return info
    }

    private func occupied(_ relative: String) -> Bool {
        do { return try attributes(relative) != nil }
        catch { return true }
    }

    func replacement(for value: String, paths: [String]) -> String? {
        let prefix = value.hasPrefix("./") ? "./" : ""
        let relative = String(value.dropFirst(prefix.count))
        let explicit = relative.lowercased().hasSuffix(".pdf")
        let oldLeaf = (old as NSString).lastPathComponent
        let typed = (relative as NSString).lastPathComponent
        guard typed == (explicit ? oldLeaf : (oldLeaf as NSString).deletingPathExtension),
              Self.valid(explicit ? relative : relative + ".pdf"),
              resolves(relative, to: old, paths: paths, explicit: explicit) else { return nil }

        let newLeaf = (new as NSString).lastPathComponent
        let stem = (newLeaf as NSString).deletingPathExtension
        let directory = String(relative.dropLast(typed.count))
        let addExtension = explicit || stem.contains(".")
        let spelling = directory + (addExtension ? newLeaf : stem)
        if resolves(spelling, to: new, paths: paths, explicit: addExtension) {
            return prefix + spelling
        }
        // A new short name may resolve to an unrelated existing file under
        // graphicspath. Use the explicit project-relative PDF in that case.
        return prefix + new
    }

    private func resolves(_ spelling: String, to target: String, paths: [String], explicit: Bool) -> Bool {
        let suffix = explicit ? "" : "." + (target as NSString).pathExtension
        for directory in [""] + paths {
            let base = directory + spelling
            if !explicit, Self.otherExtensions.contains(where: { occupied(base + $0) }) { return false }
            let candidate = base + suffix
            if candidate == target { return true }
            if occupied(candidate) { return false }
        }
        return false
    }
}

private struct RenameDirectives {
    let original: NSString
    let units: [UInt16]
    private static let skipped = try! NSRegularExpression(pattern:
        #"\\[%\\]|%[^\r\n]*|\\(?:verb\*?|lstinline(?:\[[^\r\n\]]*\])?|mintinline\{[^{}\r\n]*\})([^a-zA-Z\s])[^\r\n]*?(?:\1|(?=\r|\n|\z))|\\begin\s*\{(verbatim\*?|Verbatim\*?|BVerbatim|LVerbatim|lstlisting|minted|comment|filecontents\*?|alltt)\}[\s\S]*?(?:\\end\s*\{\2\}|\z)"#)
    private static let images = ["includegraphics", "includepdf"]
    private static let includes = ["input", "include", "subfile"]

    init(_ text: String) {
        original = text as NSString
        var buffer = Array(text.utf16)
        let range = NSRange(location:0, length:buffer.count)
        Self.skipped.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let hit = match?.range, let span = Range(hit) else { return }
            // Leave escaped control symbols in place for the balanced parser.
            if hit.length == 2, buffer[hit.location] == 92 { return }
            buffer.replaceSubrange(span, with: repeatElement(32, count: hit.length))
        }
        units = buffer
    }

    func inherited(by file: String) throws -> [String] {
        var matches = [[String]]()
        try walk(initial: []) { name, value, _, paths in
            guard Self.includes.contains(name) else { return }
            let relative = value.hasPrefix("./") ? String(value.dropFirst(2)) : value
            let candidate = (relative as NSString).pathExtension.isEmpty ? relative + ".tex" : relative
            if candidate == file { matches.append(paths) }
        }
        guard let first = matches.first, matches.allSatisfy({ $0 == first }) else { return [] }
        return first
    }

    func walk(initial: [String], visit: (String, String, Range<Int>, [String]) -> Void) throws {
        var index = 0
        var paths = initial
        var stack = [[String]]()
        while index < units.count {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let code = units[index]
            index += 1
            if code == 123 { stack.append(paths); continue }
            if code == 125 { if let previous = stack.popLast() { paths = previous }; continue }
            guard code == 92 else { continue }
            let start = index
            while index < units.count, (65...90).contains(units[index]) || (97...122).contains(units[index]) {
                index += 1
            }
            if start == index { index += 1; continue }
            let name = String(decoding:units[start..<index],as:UTF16.self)
            if name == "begingroup" { stack.append(paths); continue }
            if name == "endgroup" { if let previous = stack.popLast() { paths = previous }; continue }
            guard Self.images.contains(name) || Self.includes.contains(name)
                    || ["begin", "end", "graphicspath", "detokenize", "url"].contains(name) else { continue }
            skipSpaces(&index)
            if index < units.count, units[index] == 42 { index += 1 }
            _ = FigureEdit.argument(units, at:&index, optional:true)
            if Self.images.contains(name) { _ = FigureEdit.argument(units, at:&index, optional:true) }
            guard let arg = FigureEdit.argument(units, at:&index, optional:false) else { continue }
            if name == "begin" { stack.append(paths); continue }
            if name == "end" { if let previous = stack.popLast() { paths = previous }; continue }
            if name == "graphicspath" { paths = directories(arg) }
            let range = trimmed(arg)
            visit(name, original.substring(with:NSRange(range)), range, paths)
        }
    }

    private func skipSpaces(_ index: inout Int) {
        while index < units.count, units[index] == 32 || (9...13).contains(units[index]) { index += 1 }
    }

    private func trimmed(_ range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound, upper = range.upperBound
        while lower < upper, units[lower] == 32 || (9...13).contains(units[lower]) { lower += 1 }
        while upper > lower, units[upper-1] == 32 || (9...13).contains(units[upper-1]) { upper -= 1 }
        return lower..<upper
    }

    private func directories(_ group: Range<Int>) -> [String] {
        var index = group.lowerBound
        var paths = [String]()
        while index < group.upperBound {
            skipSpaces(&index)
            if index == group.upperBound { break }
            guard let value = FigureEdit.argument(units, at:&index, optional:false),
                  value.upperBound < group.upperBound, paths.count < 64 else { return [] }
            let path = original.substring(with:NSRange(trimmed(value)))
            if path == "./" || path.isEmpty { continue }
            let relative = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
            guard relative.hasSuffix("/"), FigureEdit.isNativePath(relative + "image.pdf") else { return [] }
            paths.append(relative)
        }
        return paths
    }
}

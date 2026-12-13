import Darwin
import Foundation

struct UserIssue: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

enum ArticleTemplate {
    static var starter: String { L(english, chinese) }

    private static let english = #"""
    \documentclass[11pt]{article}
    \usepackage{amsmath,graphicx}
    \title{My Paper}
    \author{}
    \date{}

    \begin{document}
    \maketitle

    \section{Introduction}
    Start writing here.

    \end{document}
    """#

    private static let chinese = #"""
    \documentclass[11pt]{article}
    \usepackage{amsmath,graphicx}
    \usepackage{xeCJK}
    \setCJKmainfont[BoldFont=FandolSong-Bold.otf]{FandolSong-Regular.otf}
    \setCJKsansfont[BoldFont=FandolHei-Bold.otf]{FandolHei-Regular.otf}
    \title{我的论文}
    \author{}
    \date{}

    \begin{document}
    \maketitle

    \section{引言}
    从这里开始写作。

    \end{document}
    """#
}

struct ProjectItem: Identifiable {
    let url: URL
    let folder: Bool
    let depth: Int
    var id: URL { url }
}
struct Heading: Identifiable {
    let title: String
    let range: NSRange
    let depth: Int
    var id: Int { range.location }
}

enum Workspace {
    static let editable = Set(["tex", "sty", "cls", "bib", "txt", "md", "bst", "ltx", "cfg", "tikz", "bbl", "bbx", "cbx", "lbx", "clo", "def", "dtx", "ins", "ist", "pgf", "pgfplots", "dat", "csv"])
    static let assets = Set(["pdf", "png", "jpg", "jpeg", "eps", "svg"])
    static let ignoredFolders = Set(["node_modules", "DerivedData", "target", "dist", "Build", "vendor"])
    private static let fm = FileManager.default

    static func create(at root: URL) throws -> URL {
        try Portable.requireLocal(root.deletingLastPathComponent())
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        try Portable.requireLocal(root)
        let main = root.appendingPathComponent("main.tex")
        try Data(ArticleTemplate.starter.utf8).write(to: main, options: .withoutOverwriting)
        return main
    }

    static func newFile(named name: String, in root: URL) throws -> URL {
        try Portable.requireLocal(root)
        return try ProjectFiles(root: root).createFile(name, in: root)
    }

    static func tree(_ directory: URL, depth: Int = 0, expanded: Set<URL>? = nil) throws -> [ProjectItem] {
        guard depth < 12 else { return [] }
        let urls = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys:
            [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .isPackageKey], options: [.skipsHiddenFiles])
        let items = urls.compactMap { url -> ProjectItem? in
            guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .isPackageKey]),
                  v.isSymbolicLink != true, v.isPackage != true else { return nil }
            let folder = v.isDirectory == true
            if folder && ignoredFolders.contains(url.lastPathComponent) { return nil }
            let ext = url.pathExtension.lowercased()
            guard folder || (v.isRegularFile == true && (editable.contains(ext) || assets.contains(ext))) else { return nil }
            return ProjectItem(url: url.standardizedFileURL, folder: folder, depth: depth)
        }.sorted {
            if $0.folder != $1.folder { return $0.folder }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        return items.flatMap { item -> [ProjectItem] in
            guard item.folder, expanded?.contains(item.url) != false else { return [item] }
            let children = (try? tree(item.url, depth: depth + 1, expanded: expanded)) ?? []
            return [item] + children
        }
    }

    static func read(_ url: URL) throws -> String {
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? 0) <= 8_388_608,
              editable.contains(url.pathExtension.lowercased()) else {
            throw UserIssue(L("Open a regular LaTeX or text file up to 8 MB.", "请打开不超过 8 MB 的普通 LaTeX 或文本文件。"))
        }
        let data = try Data(contentsOf: url)
        guard let string = String(data: data, encoding: .utf8), !string.utf8.contains(0) else {
            throw UserIssue(L(
                "Convert \(url.lastPathComponent) to UTF-8 first.",
                "请先将 \(url.lastPathComponent) 转为 UTF-8 编码。"
            ))
        }
        return string
    }

    static func save(_ text: String, to url: URL, baseline: String) throws {
        try Portable.requireLocal(url)
        let onDisk = try read(url)
        guard onDisk.utf8.elementsEqual(baseline.utf8) else {
            throw UserIssue(L(
                "Another app changed \(url.lastPathComponent). Saving is paused. Save a copy or reload the file.",
                "\(url.lastPathComponent) 已被其他应用修改。已暂停保存，请另存副本或重新载入。"
            ))
        }
        guard text.utf8.count <= 8_388_608, !text.utf8.contains(0) else {
            throw UserIssue(L("The file is too large or contains invalid characters.", "文件过大或包含无效字符。"))
        }
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    static func entry(for url: URL) throws -> URL {
        let folder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let directory = folder ? url : url.deletingLastPathComponent()
        if !folder, url.pathExtension.lowercased() == "tex", try isMain(url) { return url }
        let candidates = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles])
            .map(\.standardizedFileURL).filter { $0.pathExtension.lowercased() == "tex" }.sorted { $0.path < $1.path }
        if let main = candidates.first(where: { $0.lastPathComponent.lowercased() == "main.tex" }) { return main }
        if let entry = candidates.first(where: { (try? isMain($0)) == true }) { return entry }
        if !folder && url.pathExtension.lowercased() == "tex" { return url }
        guard let first = candidates.first else {
            throw UserIssue(L(
                "This folder has no .tex files. Open the folder containing the main file.",
                "目录中没有 .tex 文件，请打开包含主文稿的文件夹。"
            ))
        }
        return first
    }

    private static func isMain(_ url: URL) throws -> Bool {
        try read(url).range(of: #"(?m)^[ \t]*\\documentclass\b"#, options: .regularExpression) != nil
    }

    static func writeFigure(_ data: Data, in root: URL) throws -> String {
        let name = "slide-\(UUID().uuidString.prefix(10).lowercased()).pdf"
        return try storeFigure(data, in: root, names: [name])
    }

    // Both imported images and slide PDFs use the same pinned directory. Exclusive
    // rename refuses existing files and symlinks, including ones added during the write.
    static func storeFigure(_ data: Data, in root: URL, names: [String]) throws -> String {
        try Portable.requireLocal(root)
        guard root.isFileURL, !root.path.utf8.contains(0),
              !names.isEmpty, names.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") &&
                  !$0.contains("/") && !$0.utf8.contains(0) }) else {
            throw UserIssue(L("Invalid figure destination.", "插图目标路径无效。"))
        }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let project = open(root.path, flags)
        guard project >= 0 else { throw UserIssue(L("Could not open the project folder.", "无法打开项目目录。")) }
        defer { close(project) }
        guard mkdirat(project, "figures", 0o755) == 0 || errno == EEXIST else {
            throw UserIssue(L("Could not create the figures folder in this project.", "无法在项目中创建 figures 文件夹。"))
        }
        try Portable.requireLocal(root.appendingPathComponent("figures", isDirectory: true))
        let folder = openat(project, "figures", flags)
        guard folder >= 0 else {
            throw UserIssue(L(
                "The figures folder must be a regular folder inside this project.",
                "figures 必须是项目中的普通文件夹。"
            ))
        }
        defer { close(folder) }
        let temporary = ".arctex-\(UUID()).tmp"
        let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw UserIssue(L("Could not create the image in the figures folder.", "无法在 figures 中创建插图。"))
        }
        defer { _ = unlinkat(folder, temporary, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        for name in names {
            if renameatx_np(folder, temporary, folder, name, UInt32(RENAME_EXCL)) == 0 {
                return "figures/" + name
            }
            if errno != EEXIST { break }
        }
        throw UserIssue(L(
            "Could not save the figure. Check write access to the figures folder.",
            "无法保存插图，请检查 figures 的写入权限。"
        ))
    }

    private static let headingPattern = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*\\(chapter|(?:sub){0,2}section|paragraph)\*?(?:\[[^\]\n]*\])?\{([^\n}]+)\}"#)
    static func outline(_ source: String) -> [Heading] {
        let string = source as NSString
        return headingPattern.matches(in: source, range: NSRange(location: 0, length: string.length)).map {
            let command = string.substring(with: $0.range(at: 1))
            let level = ["subsection": 1, "subsubsection": 2, "paragraph": 2][command] ?? 0
            return Heading(title: string.substring(with: $0.range(at: 2)), range: $0.range, depth: level)
        }
    }

    static func location(in source: String, at index: Int) -> (Int, Int) {
        let text = source as NSString
        let head = text.substring(to: min(max(0, index), text.length))
        let line = head.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        return (line, head.reversed().prefix(while: { !$0.isNewline }).count + 1)
    }
}

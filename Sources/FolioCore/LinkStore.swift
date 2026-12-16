import CryptoKit
import Darwin
import Foundation

struct FigureLink: Codable, Hashable, Identifiable, Sendable {
    var id: String { path }
    let path: String
    let source: String
    let slide: SlideLink
    let paused: Bool
    let checksum: String
    // An omitted crop means a legacy, uncropped figure.
    let crop: SlideCrop?
    // Set only by a verified sidebar rename. Legacy records have no such key.
    let importedAs: String?
    var originalKey: String { importedAs ?? path }

    init(path: String, source: String, slide: SlideLink, paused: Bool, checksum: String,
         crop: SlideCrop? = nil, importedAs: String? = nil) {
        self.path = path
        self.source = source
        self.slide = slide
        self.paused = paused
        self.checksum = checksum
        self.crop = crop
        self.importedAs = importedAs
    }

    func pausing(_ value: Bool) -> FigureLink {
        FigureLink(path: path, source: source, slide: slide, paused: value, checksum: checksum, crop: crop, importedAs: importedAs)
    }
}

struct LinkStore: Sendable {
    private let root: URL
    private let storage: URL
    private let metadata: URL

    init(root: URL, storage: URL? = nil) {
        let base = Portable.support.appendingPathComponent("Links", isDirectory: true)
        self.root = root.standardizedFileURL
        self.storage = storage ?? base
        let digest = Self.hash(Data(self.root.path.precomposedStringWithCanonicalMapping.utf8))
        metadata = self.storage.appendingPathComponent("\(digest).json")
    }

    func load() throws -> [FigureLink] {
        guard FileManager.default.fileExists(atPath: metadata.path) else { return [] }
        try requireType(storage, .typeDirectory)
        try requireType(metadata, .typeRegular)
        let bytes = try Data(contentsOf: metadata)
        guard let links = try? JSONDecoder().decode([FigureLink].self, from: bytes) else {
            throw UserIssue(L(
                "Slide sync could not start because the local link records are damaged.",
                "本机的幻灯片链接记录已损坏，未启动同步。"
            ))
        }
        try validate(links)
        return links
    }

    func save(_ links: [FigureLink]) throws {
        try validate(links)
        let fm = FileManager.default
        try fm.createDirectory(at: storage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try requireType(storage, .typeDirectory)
        if fm.fileExists(atPath: metadata.path) { try requireType(metadata, .typeRegular) }
        try JSONEncoder().encode(links).write(to: metadata, options: .atomic)
    }

    func makeLink(path: String, source: URL, slide: SlideLink, data: Data, crop: SlideCrop? = nil) throws -> FigureLink {
        let relative = try sourcePath(source)
        let link = FigureLink(path: path, source: relative, slide: slide, paused: false, checksum: Self.hash(data), crop: crop)
        _ = try currentData(link)
        return link
    }

    func switchingSource(_ link: FigureLink, to source: URL) throws -> FigureLink {
        let relative = try sourcePath(source)
        _ = try currentData(link)
        return FigureLink(path: link.path, source: relative, slide: link.slide, paused: link.paused,
                          checksum: link.checksum, crop: link.crop, importedAs: link.importedAs)
    }

    private func sourcePath(_ source: URL) throws -> String {
        let file = source.standardizedFileURL.pathComponents
        let base = root.pathComponents
        guard source.isFileURL, [nil, "", "localhost"].contains(source.host),
              file.starts(with: base), file.count > base.count else {
            throw UserIssue(L("The figure source file must belong to this project.", "插图源文件必须属于当前项目。"))
        }
        let relative = file.dropFirst(base.count).joined(separator: "/")
        _ = try sourceFile(relative)
        return relative
    }

    /// The caller has already renamed the output. Never adopt a second copy
    /// just because its checksum or a hand-edited TeX reference matches.
    func renamed(_ link: FigureLink, to path: String) throws -> FigureLink {
        try validate([link])
        let origin = path == link.originalKey ? nil : link.originalKey
        let moved = FigureLink(path: path, source: link.source, slide: link.slide, paused: link.paused,
                               checksum: link.checksum, crop: link.crop, importedAs: origin)
        return try withFigure(moved) { folder, name in
            let previous = (link.path as NSString).lastPathComponent
            var before = stat()
            if fstatat(folder, previous, &before, AT_SYMLINK_NOFOLLOW) == 0 {
                // On case-insensitive volumes both spellings may still reach the same inode.
                var after = stat()
                guard fstatat(folder, name, &after, AT_SYMLINK_NOFOLLOW) == 0,
                      before.st_dev == after.st_dev, before.st_ino == after.st_ino else {
                    throw UserIssue(L("The original file still exists. Its PowerPoint link was preserved.", "原文件仍在，已保留原有 PPT 链接。"))
                }
            } else if errno != ENOENT { throw UserIssue(L("Could not verify the original file. Check the folder permissions.", "无法核对改名前的文件，请检查目录权限。")) }
            _ = try readChecked(folder: folder, name: name, expected: link.checksum)
            return moved
        }
    }

    func isReferenced(_ link: FigureLink) -> Bool {
        guard let url = try? sourceFile(link.source), let text = try? Workspace.read(url) else { return false }
        return FigureEdit.referencedPaths(in: text).contains(link.path)
    }

    func currentData(_ link: FigureLink) throws -> Data {
        try withFigure(link) { folder, name in
            try readChecked(folder: folder, name: name, expected: link.checksum)
        }
    }

    func update(_ link: FigureLink, data: Data) throws -> FigureLink {
        try withFigure(link) { folder, name in
            // Stage in the same pinned directory. Recheck the destination *after* staging.
            let temporary = ".folio-\(UUID().uuidString).tmp"
            let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else {
                throw UserIssue(L("Could not create a temporary file in the figures folder.", "无法在 figures 中创建临时文件。"))
            }
            defer { _ = unlinkat(folder, temporary, 0) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            _ = try readChecked(folder: folder, name: name, expected: link.checksum)
            guard renameat(folder, temporary, folder, name) == 0 else {
                throw UserIssue(L(
                    "Could not update the figure. Check write access to the figures folder.",
                    "无法更新插图，请检查 figures 的写入权限。"
                ))
            }
            return FigureLink(path: link.path, source: link.source, slide: link.slide,
                              paused: link.paused, checksum: Self.hash(data), crop: link.crop, importedAs: link.importedAs)
        }
    }

    private func withFigure<T>(_ link: FigureLink, _ work: (Int32, String) throws -> T) throws -> T {
        try validate([link])
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let project = open(root.path, flags)
        guard project >= 0 else { throw UserIssue(L("The original project folder could not be found.", "找不到原项目文件夹。")) }
        defer { close(project) }
        let figures = openat(project, "figures", flags)
        guard figures >= 0 else {
            throw UserIssue(L(
                "The figures folder must be a regular folder inside this project.",
                "figures 必须是项目中的普通文件夹。"
            ))
        }
        defer { close(figures) }
        return try work(figures, (link.path as NSString).lastPathComponent)
    }

    private func readChecked(folder: Int32, name: String, expected: String) throws -> Data {
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            throw UserIssue(L(
                "The linked figure is missing or is a symbolic link. Link it again.",
                "链接图片不存在或为符号链接，请重新绑定。"
            ))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw UserIssue(L("ArcTeX can only update regular PDF files it created.", "仅支持更新本应用生成的普通 PDF。"))
        }
        let bytes = try handle.readToEnd() ?? Data()
        guard Self.hash(bytes) == expected else {
            throw UserIssue(L(
                "The figure was edited manually. Link it again to keep your changes.",
                "插图已被手动修改。为保留你的修改，请重新链接。"
            ))
        }
        return bytes
    }

    private func sourceFile(_ relative: String) throws -> URL {
        guard validSource(relative) else { throw UserIssue(L("Invalid figure source path.", "插图来源路径无效。")) }
        try requireType(root, .typeDirectory)
        let sections = relative.split(separator: "/")
        var url = root
        for (index, component) in sections.enumerated() {
            url.appendPathComponent(String(component))
            try requireType(url, index == sections.count - 1 ? .typeRegular : .typeDirectory)
        }
        return url
    }

    private func requireType(_ url: URL, _ type: FileAttributeType) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == type else {
            throw UserIssue(L("A linked path cannot contain symbolic links.", "链接路径中不能包含符号链接。"))
        }
    }

    private func validSource(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return ["tex", "ltx"].contains((path as NSString).pathExtension.lowercased())
            && !path.utf8.contains(0)
            && !components.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private func validate(_ links: [FigureLink]) throws {
        guard Set(links.map(\.path)).count == links.count, Set(links.map(\.originalKey)).count == links.count
        else { throw UserIssue(L("Each figure can link to only one slide.", "一张插图只能链接一个幻灯片。")) }
        for link in links {
            // Only files originally generated by Workspace.writeFigure can be
            // managed. Renaming never extends write access beyond figures/.
            let file = (link.path as NSString).lastPathComponent
            guard link.originalKey.range(of: #"\Afigures/slide-[0-9a-f]{8}-[0-9a-f]\.pdf\z"#,
                                         options: .regularExpression) != nil,
                  link.path == "figures/" + file, file.utf8.count <= 255,
                  (file as NSString).pathExtension.lowercased() == "pdf", FigureEdit.isNativePath(file),
                  validSource(link.source), link.slide.slideID > 0, link.slide.initialPage > 0,
                  !link.slide.deckPath.isEmpty, !link.slide.deckPath.utf8.contains(0),
                  link.checksum.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil else {
                throw UserIssue(L("Invalid slide path or identifier. Link the figure again.", "幻灯片链接路径或标识无效，请重新绑定。"))
            }
        }
    }

    private static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

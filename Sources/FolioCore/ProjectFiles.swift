import Darwin
import Foundation

/// All project changes are relative to a checked directory. A path supplied by a
/// stale outline row cannot redirect writes through a newly substituted symlink.
struct ProjectFiles {
    private let root: URL
    private let trashHandler: ((URL) throws -> URL?)?
    private let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private let exclusive = UInt32(RENAME_EXCL)

    init(root: URL, trashHandler: ((URL) throws -> URL?)? = nil) {
        self.root = root
        self.trashHandler = trashHandler
    }

    func createFile(_ name: String, in folder: URL) throws -> URL {
        try validate(name, directory: false)
        return try inDirectory(folder) { fd in
            let file = openat(fd, name, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard file >= 0 else { throw failure(L("create the file", "创建文件")) }
            guard close(file) == 0 else { throw failure(L("close the new file", "关闭新文件")) }
            return folder.appendingPathComponent(name, isDirectory: false)
        }
    }

    func createFolder(_ name: String, in folder: URL) throws -> URL {
        try validate(name, directory: true)
        return try inDirectory(folder) { fd in
            guard mkdirat(fd, name, 0o755) == 0 else { throw failure(L("create the folder", "新建文件夹")) }
            return folder.appendingPathComponent(name, isDirectory: true)
        }
    }

    func rename(_ item: ProjectItem, to name: String) throws -> URL {
        try validate(name, directory: item.folder, original: item.url.pathExtension.lowercased())
        return try withItem(item) { fd, old, info in
            if name.utf8.elementsEqual(old.utf8) { return item.url }
            var existing = stat()
            if fstatat(fd, name, &existing, AT_SYMLINK_NOFOLLOW) == 0,
               existing.st_dev == info.st_dev, existing.st_ino == info.st_ino {
                try changeSpelling(in: fd, from: old, to: name)
            } else if renameatx_np(fd, old, fd, name, exclusive) != 0 {
                throw failure(L("rename the item", "重命名"))
            }
            return item.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: item.folder)
        }
    }

    func move(_ item: ProjectItem, into folder: URL) throws -> URL {
        try withItem(item) { parent, name, _ in
            try inDirectory(folder) { destination in
                let source = item.url.pathComponents
                guard !item.folder || !folder.pathComponents.starts(with: source) else {
                    throw UserIssue(L(
                        "A folder cannot be moved into itself or one of its subfolders.",
                        "文件夹不能移动到自身或自己的子目录中。"
                    ))
                }
                if folder.pathComponents == Array(source.dropLast()) { return item.url }
                guard renameatx_np(parent, name, destination, name, exclusive) == 0 else {
                    throw failure(L("move the item", "移动"))
                }
                return folder.appendingPathComponent(name, isDirectory: item.folder)
            }
        }
    }

    func duplicate(_ item: ProjectItem) throws -> URL {
        try withItem(item) { parent, name, _ in
            let temporary = ".arctex-copy-" + UUID().uuidString
            try copyNode(name, from: parent, as: temporary, into: parent, depth: 0)
            do {
                for index in 1...10000 {
                    let candidate = copyName(item, index: index)
                    if renameatx_np(parent, temporary, parent, candidate, exclusive) == 0 {
                        return item.url.deletingLastPathComponent().appendingPathComponent(candidate, isDirectory: item.folder)
                    }
                    guard errno == EEXIST else { throw failure(L("create a copy", "创建副本")) }
                }
                throw UserIssue(L(
                    "Too many copies share this name. Rename the original file first.",
                    "同名副本过多，请先重命名原文件。"
                ))
            } catch {
                discardStaging(named: temporary, parent: parent)
                throw error
            }
        }
    }

    /// The host supplies a recoverable destination on the chosen volume.
    /// There is deliberately no removeItem fallback for a user document.
    @discardableResult
    func trash(_ item: ProjectItem) throws -> URL? {
        try withItem(item) { _, _, _ in
            guard let trashHandler else {
                throw UserIssue(L("Trash is unavailable. ArcTeX kept the original file.", "回收站不可用，已保留原文件。"))
            }
            return try trashHandler(item.url)
        }
    }

    private func components(_ url: URL) throws -> [String] {
        let base = root.pathComponents
        let path = url.pathComponents
        guard root.isFileURL, url.isFileURL, [nil, "", "localhost"].contains(root.host),
              [nil, "", "localhost"].contains(url.host), !root.path.utf8.contains(0),
              !base.contains(".."), path.starts(with: base) else {
            throw UserIssue(L("Choose an item in the current project.", "请在当前项目内操作。"))
        }
        let result = Array(path.dropFirst(base.count))
        guard result.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("/") && !$0.utf8.contains(0) })
        else { throw UserIssue(L("Choose a visible item inside the project.", "无法操作项目外的路径或隐藏文件。")) }
        return result
    }

    private func inDirectory<T>(_ directory: URL, _ work: (Int32) throws -> T) throws -> T {
        let parts = try components(directory)
        try Portable.requireLocal(root)
        try Portable.requireLocal(directory)
        var current = open(root.path, directoryFlags)
        guard current >= 0 else { throw failure(L("open the project folder", "打开项目目录")) }
        defer { close(current) }
        for part in parts {
            let next = openat(current, part, directoryFlags)
            guard next >= 0 else { throw failure(L("open the folder", "打开文件夹")) }
            close(current)
            current = next
        }
        return try work(current)
    }

    private func withItem<T>(_ item: ProjectItem, _ work: (Int32, String, stat) throws -> T) throws -> T {
        guard let name = try components(item.url).last else {
            throw UserIssue(L("The project root cannot be modified here.", "不可操作项目根目录。"))
        }
        try Portable.requireLocal(item.url)
        guard item.folder || Workspace.editable.contains(item.url.pathExtension.lowercased())
            || Workspace.assets.contains(item.url.pathExtension.lowercased()) else {
            throw UserIssue(L("Unsupported file type.", "不支持该文件类型。"))
        }
        return try inDirectory(item.url.deletingLastPathComponent()) { fd in
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  item.folder ? info.st_mode & S_IFMT == S_IFDIR :
                      (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)
            else {
                throw UserIssue(L(
                    "The project changed or the selected file is a link. Refresh and try again.",
                    "项目已变化，或所选文件为链接。请刷新后重试。"
                ))
            }
            return try work(fd, name, info)
        }
    }

    private func validate(_ name: String, directory: Bool, original: String? = nil) throws {
        guard !name.isEmpty, name.utf8.count <= 255, !name.hasPrefix("."), !name.hasSuffix("."),
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              !name.contains("/"), !name.contains(":"), !name.contains("\\") else {
            throw UserIssue(L(
                "Use a name without path separators, surrounding spaces, or a leading dot.",
                "请使用有效名称，不能包含路径分隔符、首尾空格或以点开头。"
            ))
        }
        let ext = (name as NSString).pathExtension.lowercased()
        if directory {
            guard !Workspace.ignoredFolders.contains(name),
                  !["app", "bundle", "framework", "rtfd", "pages", "numbers", "key", "xcodeproj", "xcworkspace"].contains(ext)
            else {
                throw UserIssue(L(
                    "The sidebar hides folders with this name. Choose another name.",
                    "该名称会被文件栏隐藏，请使用其他文件夹名称。"
                ))
            }
        } else if let original, Workspace.assets.contains(original) {
            guard original == ext else {
                throw UserIssue(L("Keep the original file extension when renaming an image.", "重命名图片时请保留原文件后缀。"))
            }
        } else if !Workspace.editable.contains(ext) {
            throw UserIssue(L(
                "Enter a filename with a supported extension, such as intro.tex, papers.bib, or style.sty.",
                "请填写支持的文件名和后缀，例如 intro.tex、papers.bib 或 style.sty。"
            ))
        }
    }

    private func changeSpelling(in parent: Int32, from old: String, to new: String) throws {
        // On a case-insensitive volume the destination aliases the existing entry.
        let temporary = ".arctex-rename-" + UUID().uuidString
        guard renameatx_np(parent, old, parent, temporary, exclusive) == 0 else {
            throw failure(L("rename the item", "重命名"))
        }
        guard renameatx_np(parent, temporary, parent, new, exclusive) == 0 else {
            let error = failure(L("rename the item", "重命名"))
            guard renameatx_np(parent, temporary, parent, old, exclusive) == 0 else {
                throw UserIssue(L(
                    "The original name is in use. ArcTeX saved the original as \(temporary) in the same folder.",
                    "原位置已被占用，原文件保存在同目录的 \(temporary)。"
                ))
            }
            throw error
        }
    }

    private func copyName(_ item: ProjectItem, index: Int) -> String {
        let ext = item.folder ? "" : "." + item.url.pathExtension
        let suffix = (index == 1 ? L(" copy", " 副本") : L(" copy \(index)", " 副本 \(index)")) + ext
        var stem = item.folder ? item.url.lastPathComponent : item.url.deletingPathExtension().lastPathComponent
        while !stem.isEmpty, stem.utf8.count + suffix.utf8.count > 255 { stem.removeLast() }
        return (stem.isEmpty ? L("File", "文件") : stem) + suffix
    }

    private func copyNode(_ name: String, from source: Int32, as target: String, into destination: Int32,
                          depth: Int) throws {
        guard depth < 64 else { throw UserIssue(L("The folder tree is too deep to copy.", "目录层级过深，未复制。")) }
        var info = stat()
        guard fstatat(source, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw failure(L("read the original", "读取原件"))
        }
        if info.st_mode & S_IFMT == S_IFDIR {
            try copyFolder(name, from: source, as: target, into: destination, depth: depth)
        } else if info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 {
            try copyFile(name, from: source, as: target, into: destination)
        } else {
            throw UserIssue(L(
                "Copy canceled because the folder contains a link or special file.",
                "目录中含有链接或特殊文件，已取消复制。"
            ))
        }
    }

    private func copyFile(_ name: String, from source: Int32, as target: String, into destination: Int32) throws {
        let input = openat(source, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard input >= 0 else { throw failure(L("read the original", "读取原件")) }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw UserIssue(L("The source file changed. ArcTeX canceled the copy.", "源文件已变化，未复制。"))
        }
        let output = openat(destination, target, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard output >= 0 else { throw failure(L("create a copy", "创建副本")) }
        defer { close(output) }
        guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
            let error = failure(L("copy the file", "复制文件"))
            _ = unlinkat(destination, target, 0)
            throw error
        }
    }

    private func copyFolder(_ name: String, from source: Int32, as target: String, into destination: Int32,
                            depth: Int) throws {
        let input = openat(source, name, directoryFlags)
        guard input >= 0 else { throw failure(L("read the folder", "读取文件夹")) }
        defer { close(input) }
        guard mkdirat(destination, target, 0o700) == 0 else { throw failure(L("create a copy", "创建副本")) }
        do {
            let output = openat(destination, target, directoryFlags)
            guard output >= 0 else { throw failure(L("open the copy", "打开副本")) }
            defer { close(output) }
            for entry in try entries(input) {
                try copyNode(entry, from: input, as: entry, into: output, depth: depth + 1)
            }
        } catch {
            discardStaging(named: target, parent: destination)
            throw error
        }
    }

    private func entries(_ fd: Int32) throws -> [String] {
        let handle = dup(fd)
        guard handle >= 0 else { throw failure(L("read the directory", "读取目录")) }
        guard let stream = fdopendir(handle) else { close(handle); throw failure(L("read the directory", "读取目录")) }
        defer { closedir(stream) }
        var result = [String]()
        while true {
            errno = 0
            guard let row = readdir(stream) else {
                if errno != 0 { throw failure(L("read the directory", "读取目录")) }
                return result
            }
            let length = Int(row.pointee.d_namlen)
            let name = withUnsafePointer(to: &row.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: length + 1) { String(validatingUTF8: $0) }
            }
            guard let name else { throw UserIssue(L("This folder contains an invalid filename.", "目录中存在无效的文件名。")) }
            if name != "." && name != ".." { result.append(name) }
        }
    }

    private func discardStaging(named name: String, parent: Int32) {
        let fd = openat(parent, name, directoryFlags)
        guard fd >= 0 else { _ = unlinkat(parent, name, 0); return }
        defer { close(fd) }
        do {
            for child in try entries(fd) { discardStaging(named: child, parent: fd) }
            if unlinkat(parent, name, AT_REMOVEDIR) != 0 { throw failure(L("remove the temporary copy", "清理副本")) }
        } catch {
            NSLog("ArcTeX could not remove the temporary copy (error %ld).", (error as NSError).code)
        }
    }

    // Read errno before formatting the action, since localization may call system APIs.
    private func failure(_ describe: @autoclosure () -> String) -> UserIssue {
        let code = errno
        let action = describe()
        switch code {
        case EEXIST, ENOTEMPTY:
            return UserIssue(L(
                "A file or folder with this name already exists here. Choose another name.",
                "该位置已有同名文件或文件夹，请使用其他名称。"
            ))
        case ENOENT: return UserIssue(L("The file or folder has moved. Refresh the sidebar.", "文件或文件夹已移走，请刷新文件栏。"))
        case ELOOP, ENOTDIR:
            return UserIssue(L(
                "The path contains a link or does not point to a regular folder.",
                "该路径包含链接或不是普通文件夹。"
            ))
        case ENOSPC: return UserIssue(L("There is not enough disk space to \(action).", "磁盘剩余空间不足，无法\(action)。"))
        default:
            return UserIssue(L(
                "Could not \(action). Check the name and read/write permissions.",
                "无法\(action)，请检查名称和读写权限。"
            ))
        }
    }
}

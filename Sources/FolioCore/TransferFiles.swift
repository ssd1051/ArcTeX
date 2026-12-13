import CryptoKit
import Darwin
import Foundation

/// Never walk hidden/project metadata or stage the user's whole work tree.
struct TransferTree: Sendable {
    static let extensions: Set<String> = [
        "tex", "ltx", "cls", "sty", "bst", "bib", "tikz", "bbx", "cbx", "def", "clo", "cfg",
        "png", "jpg", "jpeg", "pdf", "svg", "eps", "csv", "dat", "txt", "md", "otf", "ttf"
    ]
    static let blocked: Set<String> = [
        "build", "dist", "cache", "caches", "target", "temp", "tmp", "node_modules", "vendor", "deriveddata",
        "private", "secret", "secrets", "password", "passwords", "credential", "credentials", "token", "tokens",
        "auth", "backup", "backups", "apikey", "apikeys", "keychain", "confidential", "id_rsa", "id_ed25519"
    ]
    static let maximum = 64 * 1024 * 1024
    let root: URL
    let device: dev_t
    let inode: ino_t

    init(_ root: URL) throws {
        guard root.isFileURL else { throw UserIssue(L("Choose a local sync folder.", "同步文件夹必须位于本机。")) }
        let dir = root.standardizedFileURL
        var info = stat()
        guard lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw UserIssue(L("The sync folder is missing or is a symbolic link.", "同步文件夹不存在或是符号链接。"))
        }
        self.root = dir
        self.device = info.st_dev
        self.inode = info.st_ino
    }

    static func supported(_ name: String) -> Bool {
        let lower = name.lowercased()
        let base = (lower as NSString).deletingPathExtension
        let words = base.components(separatedBy: CharacterSet.alphanumerics.inverted)
        guard !name.hasPrefix("."), !name.hasPrefix("~"), !blocked.contains(lower), !blocked.contains(base),
              blocked.isDisjoint(with: words), !lower.contains("api_key"), !lower.contains("api-key"),
              !lower.contains("私密"), !lower.contains("密钥"), !lower.contains("密码") else { return false }
        return true
    }

    private static func checkComponent(_ name: String) throws {
        guard !name.isEmpty, name.utf8.count <= 255, name != ".", name != "..",
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              !name.contains("/"), !name.contains(":"), !name.contains("\\"),
              !name.hasPrefix("-"), !name.hasSuffix(" "), !name.hasSuffix(".") else {
            throw UserIssue(L("The project contains an unsafe or incompatible filename.", "项目中存在不安全或不兼容的文件名。"))
        }
    }

    func scan(main: String, identities: inout [String: String]) throws -> [String:String] {
        let fm = FileManager.default
        var hashes: [String:String] = [:]
        var remaining = 512 * 1024 * 1024
        var queue: [(URL,String,Int)] = [(root,"",0)]
        var total = 0
        while let (directory, prefix, depth) = queue.popLast() {
            try Task.checkCancellation()
            guard depth <= 24 else { throw UserIssue(L("The project folder tree is too deep.", "项目目录层级过深。")) }
            let names = try fm.contentsOfDirectory(atPath: directory.path)
            total += names.count
            guard total <= 12000 else {
                throw UserIssue(L("Too many files. Choose a smaller project folder.", "文件过多，请选择更小的论文项目目录。"))
            }
            for name in names where Self.supported(name) {
                try Task.checkCancellation()
                let path = prefix + name
                guard !Self.isOutput(path, main) else { continue }
                let url = directory.appendingPathComponent(name)
                var meta = stat()
                guard lstat(url.path, &meta) == 0 else { throw Self.changed(path) }
                let isDir = meta.st_mode & S_IFMT == S_IFDIR
                guard isDir || Self.extensions.contains(url.pathExtension.lowercased()) else { continue }
                try Self.checkComponent(name)
                try Self.record(path, directory: isDir, identities: &identities)
                if isDir { queue.append((url,path + "/",depth + 1)); continue }
                guard meta.st_size <= remaining else {
                    throw UserIssue(L("The files selected for sync exceed 512 MB in total.", "同步文件总大小超过 512 MB。"))
                }
                let data = try read(path)
                remaining -= data.count
                guard remaining >= 0 else {
                    throw UserIssue(L("The files selected for sync exceed 512 MB in total.", "同步文件总大小超过 512 MB。"))
                }
                hashes[path] = Self.digest(data)
            }
        }
        return hashes
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func record(_ path: String, directory: Bool, identities: inout [String:String]) throws {
        let key = path.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
        let value = path + (directory ? "/" : "")
        if let previous = identities[key], !previous.utf8.elementsEqual(value.utf8) {
            throw UserIssue(L(
                "Rename \(path) to resolve a conflict in case, Unicode spelling, or file and folder names.",
                "检测到大小写、Unicode 或文件和文件夹名称冲突，请先重命名：\(path)"
            ))
        }
        identities[key] = value
    }

    private static func isOutput(_ path: String, _ main: String) -> Bool {
        guard !path.contains("/"), path.lowercased().hasSuffix(".pdf") else { return false }
        let stem = (main as NSString).deletingPathExtension.lowercased()
        let name = path.dropLast(4).lowercased()
        if name == stem { return true }
        // Only the fallback names PreviewStore generates, never similarly named figures.
        for brand in ["arctex", "foliotex"] {
            let base = stem + "-" + brand
            if name == base { return true }
            guard name.hasPrefix(base + "-") else { continue }
            let suffix = name.dropFirst(base.count + 1)
            return Int(suffix).map { (2..<10000).contains($0) && String($0) == suffix } ?? false
        }
        return false
    }

    static func changed(_ path: String) -> UserIssue {
        UserIssue(L(
            "The file \(path) changed or is no longer available. Compare again.",
            "文件在检查后已变化或不再可用，请重新比较：\(path)"
        ))
    }

    func read(_ path: String) throws -> Data {
        try atParent(path, create: false) { folder, name in
            guard let data = try Self.readAt(folder, name) else { throw Self.changed(path) }
            return data
        }
    }

    private static func readAt(_ dir: Int32, _ name: String) throws -> Data? {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw UserIssue(L(
                "Cannot read \(name). Check for symbolic links and read permissions.",
                "无法读取文件或遇到符号链接：\(name)"
            ))
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
              before.st_size <= maximum else {
            throw UserIssue(L(
                "The file \(name) must be a regular file up to 64 MB without hard links.",
                "仅支持不超过 64 MB 的普通文件，不支持硬链接：\(name)"
            ))
        }
        let data = try file.read(upToCount: Int(before.st_size) + 1) ?? Data()
        var after = stat()
        guard data.count == before.st_size, fstatat(dir, name, &after, AT_SYMLINK_NOFOLLOW) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size, after.st_nlink == 1,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw changed(name) }
        return data
    }

    func write(_ data: Data, path: String, replacing hash: String?) throws {
        try atParent(path, create: true) { dir, name in
            let temp = ".transfer-\(UUID().uuidString)"
            let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw UserIssue(L("Could not write to the project folder.", "无法在项目目录写入文件。")) }
            defer { _ = unlinkat(dir, temp, 0) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.close()
            guard try Self.readAt(dir, name).map(Self.digest) == hash else { throw Self.changed(path) }
            let flags = hash == nil ? UInt32(RENAME_EXCL) : 0
            guard renameatx_np(dir, temp, dir, name, flags) == 0 else { throw Self.changed(path) }
        }
    }

    func removeNew(_ path: String, hash: String) throws {
        try atParent(path, create: false) { dir, name in
            guard try Self.readAt(dir, name).map(Self.digest) == hash, unlinkat(dir, name, 0) == 0 else {
                throw Self.changed(path)
            }
        }
    }

    // Pin each directory, including newly created ones. A path replaced with a
    // symbolic link after the review cannot redirect a file write elsewhere.
    private func atParent<T>(_ path: String, create: Bool, operation: (Int32, String) throws -> T) throws -> T {
        let parts = path.components(separatedBy: "/")
        for component in parts { try Self.checkComponent(component) }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(root.path, flags)
        guard fd >= 0 else { throw Self.changed(path) }
        defer { close(fd) }
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_dev == device, current.st_ino == inode else {
            throw Self.changed(path)
        }
        for component in parts.dropLast() {
            if create && mkdirat(fd, component, 0o700) != 0 && errno != EEXIST { throw Self.changed(path) }
            let next = openat(fd, component, flags)
            guard next >= 0 else { throw Self.changed(path) }
            close(fd)
            fd = next
        }
        return try operation(fd, parts[parts.count - 1])
    }
}

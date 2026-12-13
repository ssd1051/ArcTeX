import Foundation
import Darwin

/// The app uses the signed-in user's home for CLI discovery and credentials.
/// Test processes keep all application data below the checkout's Build directory.
enum Portable {
    private static let fm = FileManager.default
    #if CHECK
    static let home = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        .appendingPathComponent("Build/PortableTests/Home", isDirectory: true)
    static let data = home.appendingPathComponent("Library/Application Support/ArcTeX", isDirectory: true)
    #else
    static let home = fm.homeDirectoryForCurrentUser
    static let data = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? home.appendingPathComponent("Library/Application Support", isDirectory: true))
        .appendingPathComponent("ArcTeX", isDirectory: true)
    #endif
    static let support = data
    static let temp = data.appendingPathComponent("Temp", isDirectory: true)
    static let trash = data.appendingPathComponent("Trash", isDirectory: true)
    static let preferences = data.appendingPathComponent("Preferences", isDirectory: true)

    static func requireLocal(_ url: URL) throws {
        guard isLocalPath(url) else {
            throw UserIssue(L("Choose a local file or folder without symbolic links. Check that the disk is connected.",
                              "请选择不含符号链接的本地文件或文件夹，并确认磁盘已连接。"))
        }
    }

    /// Inspect the existing prefix, including the final component. A missing leaf
    /// is valid for new projects. Never create a replacement for a missing mount.
    fileprivate static func isLocalPath(_ url: URL) -> Bool {
        let parts = url.pathComponents
        guard url.isFileURL, [nil, "", "localhost"].contains(url.host),
              parts.first == "/", parts.count >= 2, !url.path.utf8.contains(0),
              !parts.contains(".."), !parts.contains(".") else { return false }
        var existing = ""
        for (index, name) in parts.enumerated().dropFirst() {
            let next = existing + "/" + name
            var info = stat()
            if lstat(next, &info) != 0 {
                guard errno == ENOENT, existing != "/Volumes", !existing.isEmpty else { return false }
                break
            }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFDIR || (kind == S_IFREG && index == parts.count - 1) else { return false }
            existing = next
        }
        var mount = statfs()
        return statfs(existing, &mount) == 0 && mount.f_flags & UInt32(MNT_LOCAL) != 0
    }

    static func bootstrap() throws {
        for dir in [data, temp, preferences, TeXStorage.current.cacheDirectory, TeXStorage.current.arcCache] {
            try requireLocal(dir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try requireLocal(dir)
            guard fm.isWritableFile(atPath: dir.path) else {
                throw UserIssue(L("ArcTeX needs write access to its application data and caches.",
                                  "ArcTeX 需要应用数据及缓存目录的写入权限。"))
            }
        }
    }

    /// Keep recovery on the source volume. An exclusive rename either moves
    /// the complete file or directory in one step or keeps the original intact.
    static func trashDirectory(for item: URL) throws -> URL {
        try requireLocal(item)
        let anchor = fm.fileExists(atPath: item.path) ? item : item.deletingLastPathComponent()
        var source = stat(), storage = stat()
        guard lstat(anchor.path, &source) == 0, lstat(data.path, &storage) == 0 else { throw unavailable }
        if source.st_dev == storage.st_dev { return try privateDirectory(trash) }
        let properties = try anchor.resourceValues(forKeys: [.volumeURLKey])
        guard let volume = properties.allValues[.volumeURLKey] as? URL,
              anchor.pathComponents.starts(with: volume.pathComponents),
              lstat(volume.path, &storage) == 0, source.st_dev == storage.st_dev else { throw unavailable }
        return try volumeTrash(at: volume)
    }

    static func volumeTrash(at volume: URL) throws -> URL {
        try requireLocal(volume)
        return try privateDirectory(volume.appendingPathComponent(".ArcTeX-Trash-\(getuid())", isDirectory: true))
    }

    private static var unavailable: UserIssue {
        UserIssue(L("ArcTeX could not open a private Trash folder on this disk. The original is still in place.",
                    "无法在此磁盘上打开私有回收目录，原件已保留。"))
    }

    private static func privateDirectory(_ url: URL) throws -> URL {
        try requireLocal(url)
        guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else { throw unavailable }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw unavailable }
        return url
    }

    static func recoverableTrash(_ source: URL) throws -> URL {
        let root = try trashDirectory(for: source)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let target = folder.appendingPathComponent(source.lastPathComponent, isDirectory: source.hasDirectoryPath)
        let marker = folder.appendingPathComponent(".original-path")
        do {
            try Data(source.path.utf8).write(to: marker, options: .withoutOverwriting)
            try moveExclusively(source, to: target)
            return target
        } catch {
            clearRecord(folder)
            throw error
        }
    }

    static func restoreTrashed(_ source: URL, to target: URL) throws {
        let folder = source.deletingLastPathComponent()
        let root = try trashDirectory(for: target)
        let marker = folder.appendingPathComponent(".original-path")
        guard folder.deletingLastPathComponent().path == root.path,
              UUID(uuidString: folder.lastPathComponent) != nil,
              source.lastPathComponent == target.lastPathComponent, isLocalPath(marker),
              (try? Data(contentsOf: marker)) == Data(target.path.utf8) else {
            throw UserIssue(L("The original location could not be verified. The item is still in Trash.",
                              "无法验证原位置，文件仍在回收目录中。"))
        }
        try moveExclusively(source, to: target)
        clearRecord(folder)
    }

    private static func moveExclusively(_ source: URL, to target: URL) throws {
        try requireLocal(source)
        try requireLocal(target)
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY
        let from = open(source.deletingLastPathComponent().path, flags)
        guard from >= 0 else { throw unavailable }
        defer { close(from) }
        let to = open(target.deletingLastPathComponent().path, flags)
        guard to >= 0 else { throw unavailable }
        defer { close(to) }
        guard renameatx_np(from, source.lastPathComponent, to, target.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw UserIssue(L("Could not move this item. Check the folder permissions and name. The original is intact.",
                              "无法移动文件，请检查目录权限及同名文件。原件已保留。"))
        }
    }

    private static func clearRecord(_ folder: URL) {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = unlinkat(fd, ".original-path", 0)
        _ = rmdir(folder.path)
    }
}

/// Store preferences independently of the system's shared defaults database.
final class AppPreferences {
    static let shared = AppPreferences(file: Portable.preferences.appendingPathComponent("com.arctex.editor.plist"))
    private let file: URL
    private var values: [String: Any]

    init(file: URL) {
        self.file = file
        if Portable.isLocalPath(file), let bytes = try? Data(contentsOf: file),
           let dictionary = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any] {
            values = dictionary
        } else { values = [:] }
    }
    func bool(forKey key: String) -> Bool { (values[key] as? Bool) ?? false }
    func string(forKey key: String) -> String? { values[key] as? String }
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any, forKey key: String) {
        let next = values.merging([key: value]) { _, value in value }
        do {
            try Portable.requireLocal(file)
            let bytes = try PropertyListSerialization.data(fromPropertyList: next, format: .binary, options: 0)
            try bytes.write(to: file, options: .atomic)
            values = next
        } catch { NSLog("ArcTeX could not save preferences.") }
    }
}

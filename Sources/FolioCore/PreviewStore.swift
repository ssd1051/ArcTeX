import CoreGraphics
import CryptoKit
import Darwin
import Foundation

/// Only a previously recorded file with matching identity and bytes is eligible
/// for replacement. User exports and untracked outputs are never adopted.
struct PreviewStore: Sendable {
    private struct Record: Codable {
        let source: String
        let index: Int
        let checksum: String
        let device: dev_t
        let inode: ino_t
    }

    private static let lock = NSLock()
    private let main: URL
    private let storage: URL

    init(main: URL, storage: URL? = nil) {
        self.main = main.standardizedFileURL
        self.storage = storage ?? Portable.support.appendingPathComponent("Outputs", isDirectory: true)
    }

    /// Only return a PDF that this editor produced for this entry and that
    /// still matches its saved identity and digest. Never parse an unrelated PDF.
    func lastPreview() -> (url: URL, data: Data)? {
        Self.lock.withLock {
            let root = main.deletingLastPathComponent()
            let meta = storage.appendingPathComponent(Self.hash(Data(main.path.utf8)) + ".json")
            guard (try? Portable.requireLocal(main)) != nil,
                  let record = try? readRecord(meta) else { return nil }
            let folder = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else { return nil }
            defer { close(folder) }
            for target in candidates(record.index) {
                if let data = verified(folder:folder, target:target, record:record, limit:128 * 1024 * 1024) {
                    return (root.appendingPathComponent(target),data)
                }
            }
            return nil
        }
    }

    private func candidates(_ index: Int) -> [String] {
        index == 0 ? [name(index)] : [name(index),name(index,brand:"FolioTeX")]
    }

    func save(_ data: Data) throws -> URL {
        try Portable.requireLocal(main)
        try Portable.requireLocal(storage)
        guard main.isFileURL, ["tex", "ltx"].contains(main.pathExtension.lowercased()),
              main.lastPathComponent.utf8.allSatisfy({ $0 != 0 }),
              data.starts(with: "%PDF-".utf8),
              let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider),
              pdf.isUnlocked, pdf.numberOfPages > 0, pdf.page(at: 1) != nil else {
            throw UserIssue(L(
                "Could not autosave the preview. Check the main file and the PDF.",
                "未找到有效的主文稿或 PDF，未自动保存预览。"
            ))
        }
        return try Self.lock.withLock { try persist(data) }
    }

    private func persist(_ data: Data) throws -> URL {
        let fm = FileManager.default
        let root = main.deletingLastPathComponent()
        let folder = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw UserIssue(L("Could not open the document folder.", "无法打开论文所在目录。")) }
        defer { close(folder) }
        var source = stat()
        guard fstatat(folder, main.lastPathComponent, &source, AT_SYMLINK_NOFOLLOW) == 0,
              source.st_mode & S_IFMT == S_IFREG else {
                  throw UserIssue(L("The main file is missing or has moved.", "主文稿不存在或已移动。"))
              }

        try fm.createDirectory(at: storage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let meta = storage.appendingPathComponent(Self.hash(Data(main.path.utf8)) + ".json")
        let attrs = try fm.attributesOfItem(atPath: storage.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else {
            throw UserIssue(L("Invalid preview records folder.", "保存记录目录无效。"))
        }
        let last = try readRecord(meta)
        let temporary = ".folio-\(UUID()).tmp"
        let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw UserIssue(L(
                "Could not create a PDF in the document folder. Check write access.",
                "无法在论文目录中创建 PDF，请检查写入权限。"
            ))
        }
        defer { _ = unlinkat(folder, temporary, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        var staged = stat()
        guard fstat(fd, &staged) == 0 else { throw UserIssue(L("Could not verify the preview file.", "无法验证预览文件。")) }
        try file.close()

        let (index, target) = try install(folder: folder, staged: temporary, last: last)
        let record = Record(source: main.path, index: index, checksum: Self.hash(data),
                            device: staged.st_dev, inode: staged.st_ino)
        try JSONEncoder().encode(record).write(to: meta, options: .atomic)
        return root.appendingPathComponent(target)
    }

    private func readRecord(_ meta: URL) throws -> Record? {
        var info = stat()
        if lstat(meta.path, &info) != 0, errno == ENOENT { return nil }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw UserIssue(L(
                "The preview record was replaced. Check the local records for this project.",
                "预览保存记录被替换，请检查该项目的本地记录。"
            ))
        }
        let data = try Data(contentsOf: meta)
        guard let record = try? JSONDecoder().decode(Record.self, from: data),
              record.source == main.path, (0..<10000).contains(record.index) else {
            throw UserIssue(L("The preview record is invalid. ArcTeX kept the original PDF.", "预览保存记录无效，已保留原 PDF。"))
        }
        return record
    }

    private func install(folder: Int32, staged: String, last: Record?) throws -> (Int, String) {
        if let last {
            // Pre-1.6 records store an index only. Require the same identity and bytes for either name.
            if let target = candidates(last.index).first(where: { verified(folder: folder, target: $0, record: last) != nil }) {
                guard renameat(folder, staged, folder, target) == 0 else {
                    throw UserIssue(L(
                        "Could not replace the previous preview. ArcTeX kept the original PDF.",
                        "无法替换先前的预览，原 PDF 已保留。"
                    ))
                }
                return (last.index, target)
            }
        }
        // Exclusive rename also protects dangling symlinks and concurrent creations.
        for index in 0..<10000 {
            let target = name(index)
            if renameatx_np(folder, staged, folder, target, UInt32(RENAME_EXCL)) == 0 { return (index, target) }
            if errno != EEXIST { break }
        }
        throw UserIssue(L(
            "Could not create a new preview file. Check write access to the project folder.",
            "无法创建新的预览文件，请检查项目目录的写入权限。"
        ))
    }

    private func verified(folder: Int32, target: String, record: Record, limit: Int64 = .max) -> Data? {
        let fd = openat(folder, target, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, matches(info, record), info.st_size <= limit,
              let bytes = try? file.readToEnd(), Self.hash(bytes) == record.checksum else { return nil }
        var end = stat()
        let unchanged = fstatat(folder, target, &end, AT_SYMLINK_NOFOLLOW) == 0 && matches(end, record)
            && end.st_size == info.st_size && end.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec
            && end.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
        return unchanged ? bytes : nil
    }

    private func matches(_ attributes: stat, _ record: Record) -> Bool {
        attributes.st_mode & S_IFMT == S_IFREG && attributes.st_nlink == 1
            && attributes.st_dev == record.device && attributes.st_ino == record.inode
    }

    private func name(_ index: Int, brand: String = "ArcTeX") -> String {
        let stem = main.deletingPathExtension().lastPathComponent
        let suffix = index == 0 ? "" : (index == 1 ? "-\(brand)" : "-\(brand)-\(index)")
        return stem + suffix + ".pdf"
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

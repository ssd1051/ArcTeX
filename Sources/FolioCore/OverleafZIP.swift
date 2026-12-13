import Darwin
import Foundation

/// Offline Overleaf source exchange. No shell commands, account or network
/// access. The caller owns the empty staging area and the destination picker.
enum OverleafZIP {
    private static let entryLimit = 5_000
    private static let fileLimit: Int64 = 128 * 1_024 * 1_024
    private static let totalLimit: Int64 = 512 * 1_024 * 1_024
    private static let chunk = 64 * 1_024
    private static let fm = FileManager.default

    private enum Issue: LocalizedError {
        case invalid, limit, name, conflict, read, write
        var errorDescription: String? {
            switch self {
            case .invalid:
                return L(
                    "Choose a valid, unencrypted ZIP of the Overleaf project source.",
                    "请选择有效、未加密的 Overleaf 项目源码 ZIP。"
                )
            case .limit:
                return L(
                    "The ZIP exceeds the limits of 5,000 entries, 128 MB per file, or 512 MB total after extraction.",
                    "项目过大。最多 5000 项，单文件 128 MB，解压后总计 512 MB。"
                )
            case .name:
                return L(
                    "The ZIP contains an unsafe filename, a link, or a special file. Check the archive and try again.",
                    "ZIP 含不安全的文件名、链接或特殊文件，请检查后重试。"
                )
            case .conflict:
                return L(
                    "The destination contains files, or the ZIP has duplicate paths or names that differ only in case.",
                    "目标已有文件，或 ZIP 中存在重复和大小写冲突的路径。"
                )
            case .read:
                return L(
                    "Could not read the selected file. Check whether it was moved or changed during sync.",
                    "无法读取选定文件。请检查文件是否存在且没有在同步时变动。"
                )
            case .write:
                return L(
                    "Could not write the ZIP or temporary folder. Check free space and folder permissions.",
                    "无法写入 ZIP 或临时目录，请检查剩余空间和文件夹权限。"
                )
            }
        }
    }

    static func unpack(_ url: URL, to folder: URL) async throws {
        try Task.checkCancellation()
        guard folder.isFileURL, url.isFileURL else { throw Issue.name }
        try checkDirectory(folder)
        guard try fm.contentsOfDirectory(atPath: folder.path).isEmpty else { throw Issue.conflict }
        let stage = folder.appendingPathComponent(".folio-zip-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        try withUTF8 { try extract(url, stage) }
        try Task.checkCancellation()
        let children = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
        guard !children.isEmpty else { throw Issue.invalid }
        for child in children {
            try fm.moveItem(at: child, to: folder.appendingPathComponent(child.lastPathComponent))
        }
    }

    static func pack(_ paths: [String], from folder: URL, to url: URL) async throws {
        try Task.checkCancellation()
        guard folder.isFileURL, url.isFileURL, !paths.isEmpty else { throw Issue.name }
        guard paths.count <= entryLimit else { throw Issue.limit }
        try checkDirectory(folder)
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == EEXIST ? Issue.conflict : Issue.write }
        var complete = false
        defer {
            close(fd)
            if !complete { unlink(url.path) }
        }
        try withUTF8 { try write(paths.sorted(), folder, fd) }
        complete = true
    }

    private static func checkDirectory(_ directory: URL) throws {
        var statInfo = stat()
        guard lstat(directory.path, &statInfo) == 0, statInfo.st_mode & S_IFMT == S_IFDIR else { throw Issue.name }
    }

    // libarchive converts entry names through the current thread's locale.
    // The GUI can be launched with LANG=C. Never change the process locale.
    private static func withUTF8(_ work: () throws -> Void) throws {
        guard let locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil) else { throw Issue.name }
        let previous = uselocale(locale)
        defer { uselocale(previous); freelocale(locale) }
        try work()
    }

    private struct Manifest {
        var entries = 0
        var total: Int64 = 0
        var seen = Set<String>()
        var names: [String: String] = [:]

        mutating func accept(_ path: String, size: Int64) throws {
            entries += 1
            guard entries <= entryLimit, size >= 0, size <= fileLimit, total <= totalLimit - size else { throw Issue.limit }
            total += size
            let normalized = path.precomposedStringWithCanonicalMapping
            guard seen.insert(normalized.lowercased()).inserted else { throw Issue.conflict }
            var prefix = ""
            for part in normalized.split(separator: "/") {
                prefix += "/" + part
                let key = prefix.lowercased()
                if let old = names[key], old != prefix { throw Issue.conflict }
                names[key] = prefix
            }
        }
    }

    private static func validate(_ path: String) throws -> [String] {
        guard !path.isEmpty, path.utf8.count <= 1_024, !path.contains("\\"), !path.contains(":"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { throw Issue.name }
        let parts = path.components(separatedBy: "/")
        guard parts.count <= 32, parts.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 255 && $0 != "." && $0 != ".." })
        else { throw Issue.name }
        return parts
    }

    // Bound central-directory work before libarchive indexes it. Also validate
    // names before libarchive normalizes Windows path separators. Overleaf
    // source bundles don't need multi-volume archives or ZIP64 central records.
    private static func preflight(fd: Int32, length: Int) throws {
        let count = min(length, 65_535 + 22)
        let tail = try block(fd, offset: length - count, count: count)
        guard let marker = tail.range(of: Data([80, 75, 5, 6]), options: .backwards)?.lowerBound,
              marker + 22 <= count, marker + 22 + value(tail, marker + 20) == count,
              value(tail, marker + 4, 4) == 0 else { throw Issue.invalid }
        let entries = value(tail, marker + 10)
        let size = value(tail, marker + 12, 4)
        let offset = value(tail, marker + 16, 4)
        guard entries > 0, entries <= entryLimit, size <= 16 * 1_024 * 1_024 else { throw Issue.limit }
        guard entries == value(tail, marker + 8), offset + size == length - count + marker else { throw Issue.invalid }
        let records = try block(fd, offset: offset, count: size)
        var cursor = 0
        for _ in 0..<entries {
            guard cursor + 46 <= records.count, value(records, cursor, 4) == 0x02014b50 else { throw Issue.invalid }
            let start = cursor + 46
            let end = start + value(records, cursor + 28)
            guard end <= records.count, !records[start..<end].contains(92), !records[start..<end].contains(0)
            else { throw Issue.name }
            cursor = end + value(records, cursor + 30) + value(records, cursor + 32)
        }
        guard cursor == size else { throw Issue.invalid }
    }

    private static func value(_ data: Data, _ start: Int, _ length: Int = 2) -> Int {
        data[start..<(start + length)].reversed().reduce(0) { ($0 << 8) | Int($1) }
    }

    private static func block(_ fd: Int32, offset: Int, count: Int) throws -> Data {
        guard count > 0 else { throw Issue.invalid }
        var bytes = Data(count: count)
        guard bytes.withUnsafeMutableBytes({ pread(fd, $0.baseAddress!, count, off_t(offset)) }) == count else {
            throw Issue.invalid
        }
        return bytes
    }

    private static func extract(_ file: URL, _ stage: URL) throws {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Issue.read }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { throw Issue.invalid }
        guard info.st_size <= totalLimit + 16 * 1_024 * 1_024 else { throw Issue.limit }
        try preflight(fd: fd, length: Int(info.st_size))
        guard let archive = zipReader() else { throw Issue.invalid }
        defer { _ = zipReaderFree(archive) }
        guard zipSupport(archive) == 0, zipReaderOpen(archive, fd, chunk) == 0 else { throw Issue.invalid }
        var manifest = Manifest()
        var completed: Int64 = 0
        while true {
            try Task.checkCancellation()
            var entry: OpaquePointer?
            let status = zipNext(archive, &entry)
            if status == 1 { break }
            guard status == 0, let entry, zipEncrypted(entry) == 0 else { throw Issue.invalid }
            let type = zipKind(entry)
            guard type == S_IFREG || type == S_IFDIR, zipSymlink(entry) == nil, zipHardlink(entry) == nil,
                  let raw = zipName(entry), let value = String(validatingUTF8: raw) else { throw Issue.name }
            let path = type == S_IFDIR && value.hasSuffix("/") ? String(value.dropLast()) : value
            let parts = try validate(path)
            let size = zipSize(entry)
            try manifest.accept(path, size: size)
            if parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }) { continue }
            let destination = stage.appendingPathComponent(path, isDirectory: type == S_IFDIR)
            if type == S_IFDIR {
                guard size == 0 else { throw Issue.invalid }
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try extractFile(archive, destination, expected: size)
                completed += 1
            }
        }
        guard completed > 0 else { throw Issue.invalid }
    }

    private static func extractFile(_ archive: OpaquePointer, _ file: URL, expected: Int64) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Issue.conflict }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var data = Data(count: chunk)
        var remaining = expected
        while true {
            try Task.checkCancellation()
            let count = data.withUnsafeMutableBytes { zipRead(archive, $0.baseAddress!, $0.count) }
            guard count >= 0, Int64(count) <= remaining else { throw Issue.invalid }
            if count == 0 { break }
            remaining -= Int64(count)
            try output.write(contentsOf: data.prefix(count))
        }
        try output.close()
        guard remaining == 0 else { throw Issue.invalid }
    }

    private static func write(_ paths: [String], _ root: URL, _ destination: Int32) throws {
        guard let archive = zipWriter() else { throw Issue.write }
        defer { _ = zipWriterFree(archive) }
        guard zipFormat(archive) == 0, zipWriterOpen(archive, destination) == 0 else { throw Issue.write }
        var manifest = Manifest()
        for path in paths {
            try Task.checkCancellation()
            let parts = try validate(path)
            guard parts.allSatisfy({ !$0.hasPrefix(".") && $0 != "__MACOSX" }) else { throw Issue.name }
            let source = try openFile(root, parts)
            defer { try? source.close() }
            var info = stat()
            guard fstat(source.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1 else { throw Issue.name }
            try manifest.accept(path, size: info.st_size)
            guard let entry = zipEntry() else { throw Issue.write }
            defer { zipEntryFree(entry) }
            zipSetKind(entry, S_IFREG)
            zipSetPerm(entry, 0o644)
            zipSetSize(entry, info.st_size)
            zipSetName(entry, path)
            guard zipHeader(archive, entry) == 0 else { throw Issue.write }
            try transfer(source, to: archive, info: info)
            guard zipFinish(archive) == 0 else { throw Issue.write }
        }
        guard zipClose(archive) == 0 else { throw Issue.write }
    }

    private static func openFile(_ root: URL, _ parts: [String]) throws -> FileHandle {
        var dir = open(root.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { throw Issue.name }
        defer { close(dir) }
        for part in parts.dropLast() {
            let next = openat(dir, part, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
            guard next >= 0 else { throw Issue.name }
            close(dir)
            dir = next
        }
        guard let name = parts.last else { throw Issue.name }
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Issue.read }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func transfer(_ source: FileHandle, to archive: OpaquePointer, info: stat) throws {
        var remaining = info.st_size
        while remaining > 0 {
            try Task.checkCancellation()
            guard let data = try source.read(upToCount: min(chunk, Int(remaining))), !data.isEmpty else { throw Issue.read }
            let count = data.withUnsafeBytes { zipWrite(archive, $0.baseAddress!, $0.count) }
            guard count == data.count else { throw Issue.write }
            remaining -= Int64(count)
        }
        var status = stat()
        guard fstat(source.fileDescriptor, &status) == 0, info.st_size == status.st_size,
              info.st_mtimespec.tv_sec == status.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == status.st_mtimespec.tv_nsec else { throw Issue.read }
    }
}

// macOS exposes the libarchive C ABI but does not ship its public headers
// in the Command Line Tools SDK. Restrict this binding to ZIP streams only.
@_silgen_name("archive_read_new") private func zipReader() -> OpaquePointer?
@_silgen_name("archive_read_support_format_zip_seekable") private func zipSupport(_ a: OpaquePointer) -> Int32
@_silgen_name("archive_read_open_fd") private func zipReaderOpen(_ a: OpaquePointer, _ fd: Int32, _ n: Int) -> Int32
@_silgen_name("archive_read_next_header") private func zipNext(_ a: OpaquePointer, _ entry: UnsafeMutablePointer<OpaquePointer?>) -> Int32
@_silgen_name("archive_read_data") private func zipRead(_ a: OpaquePointer, _ data: UnsafeMutableRawPointer, _ n: Int) -> Int
@_silgen_name("archive_read_free") private func zipReaderFree(_ a: OpaquePointer) -> Int32
@_silgen_name("archive_entry_filetype") private func zipKind(_ e: OpaquePointer) -> mode_t
@_silgen_name("archive_entry_pathname_utf8") private func zipName(_ e: OpaquePointer) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_size") private func zipSize(_ e: OpaquePointer) -> Int64
@_silgen_name("archive_entry_symlink") private func zipSymlink(_ e: OpaquePointer) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_hardlink") private func zipHardlink(_ e: OpaquePointer) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_is_encrypted") private func zipEncrypted(_ e: OpaquePointer) -> Int32
@_silgen_name("archive_write_new") private func zipWriter() -> OpaquePointer?
@_silgen_name("archive_write_set_format_zip") private func zipFormat(_ a: OpaquePointer) -> Int32
@_silgen_name("archive_write_open_fd") private func zipWriterOpen(_ a: OpaquePointer, _ fd: Int32) -> Int32
@_silgen_name("archive_write_header") private func zipHeader(_ a: OpaquePointer, _ e: OpaquePointer) -> Int32
@_silgen_name("archive_write_data") private func zipWrite(_ a: OpaquePointer, _ data: UnsafeRawPointer, _ n: Int) -> Int
@_silgen_name("archive_write_finish_entry") private func zipFinish(_ a: OpaquePointer) -> Int32
@_silgen_name("archive_write_close") private func zipClose(_ a: OpaquePointer) -> Int32
@_silgen_name("archive_write_free") private func zipWriterFree(_ a: OpaquePointer) -> Int32
@_silgen_name("archive_entry_new") private func zipEntry() -> OpaquePointer?
@_silgen_name("archive_entry_free") private func zipEntryFree(_ e: OpaquePointer)
@_silgen_name("archive_entry_set_filetype") private func zipSetKind(_ e: OpaquePointer, _ mode: mode_t)
@_silgen_name("archive_entry_set_perm") private func zipSetPerm(_ e: OpaquePointer, _ mode: mode_t)
@_silgen_name("archive_entry_set_size") private func zipSetSize(_ e: OpaquePointer, _ size: Int64)
@_silgen_name("archive_entry_set_pathname_utf8") private func zipSetName(_ e: OpaquePointer, _ name: UnsafePointer<CChar>)

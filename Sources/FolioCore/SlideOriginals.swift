import CoreGraphics
import CryptoKit
import Darwin
import Foundation

/// One recoverable, uncropped slide per figure. Never embed the original or
/// the PowerPoint path in a project or in an exported figure.
struct SlideOriginals: Sendable {
    private let project: String
    private let storage: URL
    private static let maxSize = 512 * 1024 * 1024

    init(root: URL, storage: URL? = nil) {
        project = root.standardizedFileURL.path.precomposedStringWithCanonicalMapping
        self.storage = storage ?? TeXStorage.current.arcCache
            .appendingPathComponent("SlideOriginals-v1", isDirectory: true)
    }

    func read(_ link: FigureLink) throws -> Data? {
        // A missing, damaged or unsafe cache is a miss. The caller can consult PowerPoint.
        guard let folder = try? directory(create: false) else { return nil }
        defer { close(folder) }
        let name = key(link)
        let fd = openat(folder, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        let header = SHA256.byteCount
        guard fstat(fd, &info) == 0, privateFile(info),
              info.st_size > header, info.st_size <= Self.maxSize + header,
              let tag = try? file.read(upToCount: header), tag.count == header,
              let pdf = try? file.read(upToCount: Int(info.st_size) - header),
              pdf.count + header == info.st_size, tag == signature(link, name: name, data: pdf),
              validPDF(pdf) else { return nil }
        return pdf
    }

    func save(_ bytes: Data, for link: FigureLink) throws {
        guard bytes.count <= Self.maxSize, validPDF(bytes) else {
            throw UserIssue(L(
                "To cache the original slide, use a valid, single-page PDF up to 512 MB.",
                "原图缓存需要有效的单页 PDF，大小不超过 512 MB。"
            ))
        }
        guard let folder = try directory(create: true) else { throw failure }
        defer { close(folder) }
        let temporary = ".\(UUID()).tmp"
        let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure }
        defer { _ = unlinkat(folder, temporary, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let name = key(link)
        try file.write(contentsOf: signature(link, name: name, data: bytes))
        try file.write(contentsOf: bytes)
        try file.close()
        _ = try existing(name, in: folder)
        guard renameat(folder, temporary, folder, name) == 0 else { throw failure }
    }

    func remove(_ link: FigureLink) throws {
        guard let folder = try directory(create: false) else { return }
        defer { close(folder) }
        let name = key(link)
        guard try existing(name, in: folder) else { return }
        guard unlinkat(folder, name, 0) == 0 || errno == ENOENT else { throw failure }
    }

    private func validPDF(_ bytes: Data) -> Bool {
        guard bytes.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: bytes as CFData),
              let pdf = CGPDFDocument(provider), pdf.isUnlocked, pdf.numberOfPages == 1 else { return false }
        return pdf.page(at: 1) != nil
    }

    private func key(_ link: FigureLink) -> String {
        // A sidebar rename must preserve the original slide for offline cropping.
        let identity = project + "\0" + link.originalKey.precomposedStringWithCanonicalMapping
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined() + ".slide"
    }

    // Bind the complete original to this project's specific rendered output.
    // A title change, page reorder, or source file move doesn't change that binding.
    private func signature(_ link: FigureLink, name: String, data: Data) -> Data {
        let identity = [name, link.slide.deckPath, String(link.slide.slideID), link.checksum]
            .joined(separator: "\0") + "\0"
        var digest = SHA256()
        digest.update(data: Data(identity.utf8))
        digest.update(data: data)
        return Data(digest.finalize())
    }

    private var failure: UserIssue {
        UserIssue(L(
            "Could not safely access the original slide cache. Check the cache folder permissions.",
            "无法安全存取幻灯片原图缓存，请检查本机缓存目录权限。"
        ))
    }

    private func privateFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 &&
        info.st_uid == getuid() && info.st_mode & 0o077 == 0
    }

    private func existing(_ name: String, in folder: Int32) throws -> Bool {
        var info = stat()
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw failure
        }
        guard privateFile(info) else { throw failure }
        return true
    }

    // Pin every path component before creating or opening the next one. macOS
    // exposes its temporary directories under the system /var and /tmp aliases.
    private func directory(create: Bool) throws -> Int32? {
        let path = storage.path
        guard storage.isFileURL, !path.utf8.contains(0), path.hasPrefix("/"), path != "/" else { throw failure }
        let local = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var folder = open("/", flags)
        guard folder >= 0 else { throw failure }
        do {
            for component in local.split(separator: "/") {
                guard component != ".", component != ".." else { throw failure }
                let part = String(component)
                var next = openat(folder, part, flags)
                if next < 0, errno == ENOENT {
                    guard create else { close(folder); return nil }
                    guard mkdirat(folder, part, 0o700) == 0 || errno == EEXIST else { throw failure }
                    next = openat(folder, part, flags)
                }
                guard next >= 0 else { throw failure }
                close(folder)
                folder = next
            }
            var info = stat()
            guard fstat(folder, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw failure }
            return folder
        } catch {
            close(folder)
            throw error
        }
    }
}

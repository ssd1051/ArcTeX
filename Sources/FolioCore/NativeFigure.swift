import CoreGraphics
import Darwin
import Foundation
import ImageIO

/// Plain graphicx imports never create PowerPoint metadata.
enum NativeFigure {
    struct Prepared: Sendable {
        fileprivate let data: Data
        fileprivate let project: URL
        fileprivate let identity: Identity
        fileprivate let destination: Destination

        func commit() throws -> String {
            try Task.checkCancellation()
            guard try projectIdentity(localPath(project)) == identity else {
                throw UserIssue(L("The project folder was replaced. Choose the image again.", "项目目录已被替换，请重新选择图片。"))
            }
            switch destination {
            case let .reference(relative, path, previous):
                guard try withImage(path, { try FileStamp($0.fileDescriptor) }) == previous else {
                    throw UserIssue(L("The image changed. Choose it again.", "图片已变化，请重新选择。"))
                }
                return relative
            case let .copy(names):
                return try Workspace.storeFigure(data, in: project, names: names)
            }
        }
    }

    fileprivate enum Destination: Sendable {
        case reference(String, String, FileStamp)
        case copy([String])
    }

    fileprivate struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    fileprivate struct FileStamp: Equatable, Sendable {
        let identity: Identity
        let size: off_t
        let modified: Int
        let modifiedNanos: Int
        let changed: Int
        let changedNanos: Int

        init(_ fd: Int32) throws {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1, info.st_size > 0 else {
                throw UserIssue(L("Choose a nonempty image file. Links are unsupported.", "请选择非空的普通图片文件，不支持链接。"))
            }
            identity = Identity(device: info.st_dev, inode: info.st_ino)
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    static func importFile(_ file: URL, into root: URL) throws -> String {
        try prepare(file, into: root).commit()
    }

    static func prepare(_ file: URL, into root: URL) throws -> Prepared {
        try Task.checkCancellation()
        let ext = file.pathExtension.lowercased()
        guard ["pdf", "png", "jpg", "jpeg"].contains(ext) else {
            throw UserIssue(L("Choose a PDF, PNG, or JPEG image.", "请选择 PDF、PNG 或 JPEG 图片。"))
        }
        let input = try localPath(file)
        let project = try localPath(root)
        let identity = try projectIdentity(project)
        let (data, stamp) = try read(input)
        guard valid(data, ext: ext) else {
            throw UserIssue(L(
                "The image is damaged, encrypted, or has the wrong file extension.",
                "图片损坏、已加密或与文件后缀不符。"
            ))
        }
        try Task.checkCancellation()
        let prefix = project.hasSuffix("/") ? project : project + "/"
        if input.hasPrefix(prefix) {
            let relative = String(input.dropFirst(prefix.count))
            if FigureEdit.isNativePath(relative) {
                return Prepared(data: data, project: root, identity: identity,
                                destination: .reference(relative, input, stamp))
            }
        }
        let fallback = "image-\(UUID().uuidString.lowercased().prefix(12)).\(ext)"
        let name = file.lastPathComponent
        let names = FigureEdit.isNativePath(name) && name.utf8.count <= 255 ? [name, fallback] : [fallback]
        return Prepared(data: data, project: root, identity: identity, destination: .copy(names))
    }

    private static func localPath(_ url: URL) throws -> String {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0),
              !url.path.split(separator: "/").contains(".."),
              url.host?.isEmpty != false || url.host == "localhost" else {
            throw UserIssue(L("Choose a local file and project folder.", "请选择本机文件和项目目录。"))
        }
        // /var and /tmp are system aliases on macOS. Do not resolve arbitrary
        // links before opening the source with O_NOFOLLOW_ANY.
        let value = url.path
        return value.hasPrefix("/var/") || value.hasPrefix("/tmp/") ? "/private" + value : value
    }

    private static func projectIdentity(_ path: String) throws -> Identity {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw UserIssue(L("Could not open the project folder.", "无法打开项目目录。")) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw UserIssue(L("Could not verify the project folder.", "无法确认项目目录。")) }
        return Identity(device: info.st_dev, inode: info.st_ino)
    }

    private static func withImage<T>(_ path: String, _ operation: (FileHandle) throws -> T) throws -> T {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else {
            throw UserIssue(L(
                "Could not read the image. Select the original file and check its permissions.",
                "无法读取图片，请选择原始文件并检查权限。"
            ))
        }
        return try operation(FileHandle(fileDescriptor: fd, closeOnDealloc: true))
    }

    private static func read(_ path: String) throws -> (Data, FileStamp) {
        try withImage(path) { handle in
            let before = try FileStamp(handle.fileDescriptor)
            guard let data = try handle.readToEnd(), data.count == before.size,
                  try FileStamp(handle.fileDescriptor) == before else {
                throw UserIssue(L("The image changed while ArcTeX was reading it. Try again.", "图片在读取过程中发生了变化，请重试。"))
            }
            return (data, before)
        }
    }

    private static func valid(_ data: Data, ext: String) -> Bool {
        if ext == "pdf" {
            guard data.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: data as CFData),
                  let document = CGPDFDocument(provider), document.isUnlocked,
                  document.numberOfPages > 0, document.page(at: 1) != nil else { return false }
            return true
        }
        let expected = ext == "png" ? "public.png" : "public.jpeg"
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == expected,
              CGImageSourceGetCount(source) > 0,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else { return false }
        return CGImageSourceGetStatus(source) == .statusComplete
    }
}

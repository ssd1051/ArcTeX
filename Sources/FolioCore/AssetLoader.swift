import AppKit
import Darwin
import ImageIO
import PDFKit

/// Opens a private snapshot. No preview, derived PDF or decoder cache is written to the project.
struct AssetLoader {
    private static let decoder = AssetDecoder()

    @MainActor
    static func load(_ url: URL, root: URL) async throws -> PDFDocument {
        try Task.checkCancellation()
        let result = try await decoder.open(url, root: root)
        try Task.checkCancellation()
        return result.document
    }
}

/// The decoder hands a fully built document to the main actor once, retaining no reference.
private struct LoadedDocument: @unchecked Sendable {
    let document: PDFDocument
}

// Serialize expensive conversions. Rapidly switching selections cannot start many large decodes.
private actor AssetDecoder {
    func open(_ file: URL, root: URL) throws -> LoadedDocument {
        try Task.checkCancellation()
        return try autoreleasepool {
            let ext = file.pathExtension.lowercased()
            guard Workspace.assets.contains(ext) else { throw UserIssue(L("This file type can’t be previewed.", "不支持预览这种文件。")) }
            let bytes = try AssetBytes.read(file, root: root, ext: ext)
            try Task.checkCancellation()
            if ext == "pdf" {
                guard bytes.starts(with: "%PDF-".utf8), let document = PDFDocument(data: bytes) else {
                    throw UserIssue(L("Could not read the PDF. Check that the file is complete.", "无法读取 PDF，请检查文件是否完整。"))
                }
                guard !document.isLocked else { throw UserIssue(L("Unlock the PDF before previewing it.", "PDF 已加密，请先解锁再预览。")) }
                guard document.pageCount > 0, document.page(at: 0) != nil else {
                    throw UserIssue(L("The PDF has no pages to preview.", "PDF 中没有可预览的页面。"))
                }
                return LoadedDocument(document: document)
            }
            let image: CGImage
            switch ext {
            case "png": image = try AssetRaster.decode(bytes, type: "public.png")
            case "jpg", "jpeg": image = try AssetRaster.decode(bytes, type: "public.jpeg")
            case "svg": image = try StaticSVG.render(bytes)
            case "eps": image = try EPSPreview.decode(bytes)
            default: throw UserIssue(L("This file type can’t be previewed.", "不支持预览这种文件。"))
            }
            try Task.checkCancellation()
            let size = NSSize(width: image.width, height: image.height)
            guard let page = PDFPage(image: NSImage(cgImage: image, size: size)) else {
                throw UserIssue(L("Could not create a preview. Check the image dimensions and format.", "无法创建图片预览。请检查图片尺寸和文件格式。"))
            }
            let document = PDFDocument()
            document.insert(page, at: 0)
            return LoadedDocument(document: document)
        }
    }
}

private enum AssetBytes {
    static func read(_ file: URL, root: URL, ext: String) throws -> Data {
        let parent = root.pathComponents
        let path = file.pathComponents
        guard file.isFileURL, root.isFileURL, path.starts(with: parent), path.count > parent.count else {
            throw UserIssue(L("Choose a file inside this project.", "只能预览当前项目内的文件。"))
        }
        try Portable.requireLocal(root)
        try Portable.requireLocal(file)
        let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY
        let dir = Darwin.open(root.path, flags | O_DIRECTORY)
        guard dir >= 0 else { throw UserIssue(L("The project folder is unavailable. Check its location and permissions.", "项目文件夹不可用，请检查位置和访问权限。")) }
        defer { close(dir) }
        let relative = path.dropFirst(parent.count).joined(separator: "/")
        let fd = openat(dir, relative, flags)
        guard fd >= 0 else { throw UserIssue(L("Could not open the file. Check its location and read permissions.", "无法打开文件，请检查路径、链接和读取权限。")) }
        defer { close(fd) }
        var before = stat(), directory = stat()
        guard fstat(dir, &directory) == 0, fstat(fd, &before) == 0, before.st_dev == directory.st_dev,
              before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1, before.st_size > 0 else {
            throw UserIssue(L("Choose a nonempty regular file. Links and folders can’t be previewed.", "请选择非空的普通文件，不能预览链接或文件夹。"))
        }
        let megabytes = ext == "svg" ? 8 : (ext == "pdf" ? 256 : 96)
        guard before.st_size <= megabytes * 1_048_576 else {
            throw UserIssue(L("This file exceeds the \(megabytes) MB preview limit.", "此文件超过 \(megabytes) MB，无法在编辑器内预览。"))
        }
        let bytes = try contents(fd, size: Int(before.st_size))
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_size == before.st_size, after.st_nlink == 1,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else {
            throw UserIssue(L("The file changed while it was being read. Select it again.", "文件在读取过程中发生变化，请重新选择。"))
        }
        return bytes
    }

    private static func contents(_ fd: Int32, size: Int) throws -> Data {
        var bytes = Data(count: size)
        try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let address = buffer.baseAddress else { throw UserIssue(L("Could not allocate memory for the preview.", "无法分配图片预览空间。")) }
            var offset = 0
            while offset < size {
                try Task.checkCancellation()
                let count = Darwin.read(fd, address.advanced(by: offset), min(1_048_576, size - offset))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw UserIssue(L("Could not finish reading the file. Try again.", "文件读取不完整，请稍后重试。")) }
                offset += count
            }
        }
        return bytes
    }
}

private enum AssetRaster {
    static let edge = 4096

    static func decode(_ bytes: Data, type: String) throws -> CGImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard matches(bytes, type: type), let source = CGImageSourceCreateWithData(bytes as CFData, options),
              CGImageSourceGetType(source) as String? == type, CGImageSourceGetCount(source) > 0,
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = meta[kCGImagePropertyPixelWidth] as? Int,
              let height = meta[kCGImagePropertyPixelHeight] as? Int else {
            throw UserIssue(L("The image is damaged or its contents don’t match the file extension.", "图片已损坏或内容与文件后缀不符。"))
        }
        guard (1...100_000).contains(width), (1...100_000).contains(height),
              width * height <= 120_000_000 else { throw UserIssue(L("The image resolution is too high to preview safely.", "图片分辨率过高，无法安全预览。")) }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(edge, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw UserIssue(L("The image is incomplete or uses an unsupported encoding.", "图片不完整或编码不受支持。"))
        }
        return image
    }

    private static func matches(_ bytes: Data, type: String) -> Bool {
        switch type {
        case "public.png": return bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        case "public.jpeg": return bytes.starts(with: [255, 216, 255])
        case "public.tiff": return bytes.starts(with: [73, 73, 42, 0]) || bytes.starts(with: [77, 77, 0, 42])
        default: return false
        }
    }
}

/// Only a checked, static subset is ever given to AppKit. No URL or base directory is supplied.
private final class StaticSVG: NSObject, XMLParserDelegate {
    private static let elements: Set<String> = [
        "svg", "g", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text", "tspan",
        "title", "desc", "defs", "linearGradient", "radialGradient", "stop", "clipPath", "mask", "marker",
        "symbol", "use", "pattern"
    ]
    private var elementsSeen = 0
    private var depth = 0
    private var rejected = false

    static func render(_ bytes: Data) throws -> CGImage {
        let unsafe = UserIssue(L(
            "This SVG contains unsupported content or external references. Use a static SVG without scripts or external resources, or export a PDF.",
            "此 SVG 包含不支持的内容或外部引用。请使用无脚本、无外部资源的静态 SVG 或 PDF。"))
        guard !bytes.contains(0), let xml = String(data: bytes, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw unsafe }
        let parser = XMLParser(data: bytes)
        let inspector = StaticSVG()
        parser.delegate = inspector
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), !inspector.rejected, inspector.elementsSeen > 0, inspector.depth == 0 else {
            try Task.checkCancellation()
            throw unsafe
        }
        try Task.checkCancellation()
        guard let image = NSImage(data: bytes), image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0 else { throw UserIssue(L("The SVG contains no viewable image.", "此 SVG 没有可读取的画面。")) }
        let factor = CGFloat(AssetRaster.edge) / max(image.size.width, image.size.height)
        guard factor.isFinite else { throw unsafe }
        let size = NSSize(width: max(1, (image.size.width * factor).rounded()),
                          height: max(1, (image.size.height * factor).rounded()))
        var bounds = NSRect(origin: .zero, size: size)
        guard let bitmap = image.cgImage(forProposedRect: &bounds, context: nil, hints: nil) else {
            throw UserIssue(L("Could not render the SVG. Try exporting a PDF.", "无法绘制这个 SVG，请尝试转换为 PDF。"))
        }
        return bitmap
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        depth += 1
        elementsSeen += 1
        guard !Task.isCancelled, depth <= 96, elementsSeen <= 100_000,
              (elementsSeen > 1 || name == "svg"), Self.elements.contains(name),
              attributes.allSatisfy({ Self.safe($0.key, value: $0.value) }) else {
            rejected = true
            parser.abortParsing()
            return
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        depth -= 1
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        rejected = true
        parser.abortParsing()
    }

    private static func safe(_ raw: String, value: String) -> Bool {
        let key = raw.lowercased()
        if key == "xmlns" { return value == "http://www.w3.org/2000/svg" }
        if key == "xmlns:xlink" { return value == "http://www.w3.org/1999/xlink" }
        if key == "href" || key == "xlink:href" {
            return value.range(of: #"\A#[a-zA-Z0-9_.:-]+\z"#, options: .regularExpression) != nil
        }
        guard !key.contains(":"), !key.hasPrefix("on"), !["src", "base"].contains(key) else { return false }
        let text = value.lowercased()
        if key == "style", text.range(of: #"(?:^|;)\s*(?:-webkit-)?(?:animation|transition)(?:-[\w-]+)?\s*:"#,
                                      options: .regularExpression) != nil { return false }
        guard !["@", "\\", "/*", "://", "javascript:", "data:", "file:", "image(", "image-set("]
            .contains(where: { text.contains($0) }) else { return false }
        guard text.contains("url") else { return true }
        // Allow gradients and masks only by literal ID in this same document.
        return !text.replacingOccurrences(of: #"url\(\s*['"]?#[a-z0-9_.:-]+['"]?\s*\)"#,
                                           with: "", options: .regularExpression).contains("url")
    }
}

/// EPS is executable PostScript. Extract only its DOS TIFF or ASCII EPSI preview.
private enum EPSPreview {
    private static var unsupported: UserIssue {
        UserIssue(L(
            "This EPS has no readable embedded preview. ArcTeX doesn’t run PostScript. Export the figure as a PDF or PNG.",
            "这份 EPS 没有可读取的内嵌预览。为安全起见不会执行 PostScript，请先将其导出为 PDF 或 PNG。"))
    }

    static func decode(_ bytes: Data) throws -> CGImage {
        if bytes.count >= 30, bytes.starts(with: [0xc5, 0xd0, 0xd3, 0xc6]) {
            let start = word(bytes, at: 20)
            let length = word(bytes, at: 24)
            guard start >= 30, length >= 8, start + length <= bytes.count else { throw unsupported }
            return try AssetRaster.decode(bytes.subdata(in: start..<(start + length)), type: "public.tiff")
        }
        guard bytes.starts(with: "%!PS-Adobe-".utf8),
              let mark = bytes.range(of: Data("%%BeginPreview:".utf8)),
              let end = bytes.range(of: Data("%%EndPreview".utf8), in: mark.upperBound..<bytes.endIndex),
              end.lowerBound - mark.upperBound <= 24 * 1_048_576,
              let body = String(data: bytes[mark.upperBound..<end.lowerBound], encoding: .ascii) else { throw unsupported }
        let rows = body.split(maxSplits: 524_289, whereSeparator: \.isNewline)
        guard let header = rows.first else { throw unsupported }
        let parts = header.split(maxSplits: 4, whereSeparator: \.isWhitespace)
        guard parts.count == 4, rows.count <= 524_289 else { throw unsupported }
        let fields = parts.compactMap { Int($0) }
        guard fields.count == 4, rows.count - 1 == fields[3],
              (1...4096).contains(fields[0]), (1...4096).contains(fields[1]),
              [1, 2, 4, 8].contains(fields[2]) else { throw unsupported }
        let stride = (fields[0] * fields[2] + 7) / 8
        let pixels = try unpack(rows.dropFirst(), count: stride * fields[1])
        guard let provider = CGDataProvider(data: pixels as CFData),
              let bitmap = CGImage(width: fields[0], height: fields[1], bitsPerComponent: fields[2],
                    bitsPerPixel: fields[2], bytesPerRow: stride, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil,
                    shouldInterpolate: false, intent: .defaultIntent) else { throw unsupported }
        return bitmap
    }

    private static func word(_ bytes: Data, at offset: Int) -> Int {
        (0..<4).reduce(0) { $0 | (Int(bytes[offset + $1]) << ($1 * 8)) }
    }

    private static func unpack(_ rows: ArraySlice<Substring>, count: Int) throws -> Data {
        var bytes = Data()
        var high: UInt8?
        for line in rows {
            try Task.checkCancellation()
            guard line.first == "%" else { throw unsupported }
            for character in line.dropFirst() where !character.isWhitespace {
                guard let nibble = character.hexDigitValue, bytes.count < count else { throw unsupported }
                if let first = high {
                    bytes.append(~(first | UInt8(nibble))) // EPSI defines zero as white.
                    high = nil
                } else { high = UInt8(nibble) << 4 }
            }
        }
        guard bytes.count == count, high == nil else { throw unsupported }
        return bytes
    }
}

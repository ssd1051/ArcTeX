import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// Cache native image streams, not a rasterization of the page or a scaled preview.
enum PNGCache {
    private static let slots = PNGWorkerSlots()
    private static let source = #"""
    \documentclass{article}
    \usepackage{graphicx}
    \begin{document}
    \setbox0=\hbox{\includegraphics{image.png}}
    \hoffset=-1in
    \voffset=-1in
    \shipout\hbox{\special{papersize=\the\wd0,\the\ht0}\box0}
    \end{document}
    """#

    static func wrapped(_ png: Data, binary: URL, cache: URL) async throws -> URL {
        try Task.checkCancellation()
        let dimensions = try PNGDimensions(png)
        let key = try cacheKey(png, binary: binary)
        let result = cache.appendingPathComponent(key + ".pdf")
        try prepare(cache)
        return try await slots.perform(result.path) {
            if try validFile(result, dimensions) { return result }
            let pdf = try await generate(png, binary: binary, dimensions: dimensions)
            try Task.checkCancellation()
            try prepare(cache)
            try pdf.write(to: result, options: .atomic)
            return result
        }
    }

    private static func prepare(_ cache: URL) throws {
        let fm = FileManager.default
        guard cache.isFileURL else { throw UserIssue(L("Invalid image cache folder.", "图片缓存目录无效。")) }
        try fm.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attr = try fm.attributesOfItem(atPath: cache.path)
        guard attr[.type] as? FileAttributeType == .typeDirectory,
              (attr[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw UserIssue(L(
                "The image cache must be a folder you own and cannot be a symbolic link.",
                "图片缓存目录不能为链接或其他用户的目录。"
            ))
        }
    }

    private static func cacheKey(_ png: Data, binary: URL) throws -> String {
        let tool = binary.resolvingSymlinksInPath()
        let attrs = try tool.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
        guard tool.isFileURL, attrs.isRegularFile == true, let date = attrs.contentModificationDate,
              let size = attrs.fileSize else {
                  throw UserIssue(L("Could not identify the Tectonic version.", "无法识别 Tectonic 版本。"))
              }
        var hash = SHA256()
        hash.update(data: Data([source, tool.path, String(date.timeIntervalSince1970), String(size)]
            .joined(separator: "\0").utf8))
        hash.update(data: png)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func validFile(_ file: URL, _ dimensions: PNGDimensions) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return false }
        let info = try fm.attributesOfItem(atPath: file.path)
        guard info[.type] as? FileAttributeType == .typeRegular else {
            throw UserIssue(L("Unexpected file type in the image cache.", "图片缓存文件类型异常。"))
        }
        guard (info[.size] as? NSNumber)?.intValue ?? Int.max <= PNGDimensions.maxPDF else { return false }
        return dimensions.matches(try Data(contentsOf: file, options: .mappedIfSafe))
    }

    private static func generate(_ png: Data, binary: URL, dimensions: PNGDimensions) async throws -> Data {
        let fm = FileManager.default
        let dir = TeXStorage.current.temporaryDirectory.appendingPathComponent("Folio-PNG-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        try png.write(to: dir.appendingPathComponent("image.png"), options: .withoutOverwriting)
        try Data(source.utf8).write(to: dir.appendingPathComponent("page.tex"), options: .withoutOverwriting)
        let task = Process()
        task.executableURL = binary
        task.arguments = ["--untrusted", "-C", "--reruns", "0", "page.tex"]
        task.currentDirectoryURL = dir
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try await TeXEngine.run(task, timeout: .seconds(30))
        let result = dir.appendingPathComponent("page.pdf")
        guard task.terminationStatus == 0, try validFile(result, dimensions) else {
            throw UserIssue(L(
                "The image could not be embedded at its original size. ArcTeX will use the original file.",
                "图片未能原尺寸嵌入，将使用原图。"
            ))
        }
        return try Data(contentsOf: result)
    }
}

private struct PNGDimensions {
    static let maxPDF = 128 * 1_024 * 1_024
    let width: Int
    let height: Int
    let alpha: Bool
    let points: CGSize

    init(_ data: Data) throws {
        let header = Array(data.prefix(29))
        guard (45...32 * 1_024 * 1_024).contains(data.count),
              header.starts(with: [137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]),
              header[24] == 8, [2,6].contains(header[25]), header[28] == 0,
              data.suffix(12).elementsEqual([0,0,0,0,73,69,78,68,174,66,96,130]) else {
            throw UserIssue(L(
                "Only noninterlaced 8-bit RGB or RGBA PNGs can be cached.",
                "只缓存非隔行的 8 位 RGB 或 RGBA PNG。"
            ))
        }
        width = header[16..<20].reduce(0) { $0 * 256 + Int($1) }
        height = header[20..<24].reduce(0) { $0 * 256 + Int($1) }
        alpha = header[25] == 6
        guard (1...16_384).contains(width), (1...16_384).contains(height), width * height <= 24_000_000,
              let input = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(input) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any] else {
            throw UserIssue(L("The image is too large or has an invalid format.", "图片过大或格式异常。"))
        }
        let x = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let y = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
        guard (1...9_600).contains(x), (1...9_600).contains(y) else {
            throw UserIssue(L("Invalid image resolution.", "图片分辨率异常。"))
        }
        points = CGSize(width: Double(width) * 72 / x, height: Double(height) * 72 / y)
    }

    func matches(_ bytes: Data) -> Bool {
        guard bytes.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: bytes as CFData),
              let pdf = CGPDFDocument(provider), pdf.numberOfPages == 1, let page = pdf.page(at: 1) else { return false }
        let box = page.getBoxRect(.mediaBox)
        guard abs(box.width - points.width) <= max(0.05, points.width * 0.0002),
              abs(box.height - points.height) <= max(0.05, points.height * 0.0002) else { return false }
        var resources: CGPDFDictionaryRef?
        var objects: CGPDFDictionaryRef?
        guard let dictionary = page.dictionary, CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources),
              let resources, CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return false }
        var matched = false
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            var image: CGPDFStreamRef?
            var mask: CGPDFStreamRef?
            var w = 0, h = 0
            guard CGPDFObjectGetValue(object, .stream, &image), let image, let info = CGPDFStreamGetDictionary(image),
                  CGPDFDictionaryGetInteger(info, "Width", &w), CGPDFDictionaryGetInteger(info, "Height", &h),
                  w == width, h == height, !alpha || CGPDFDictionaryGetStream(info, "SMask", &mask) else { return true }
            matched = true
            return false
        }, nil)
        return matched
    }
}

/// Serialize duplicate cache keys and bound the number of concurrent TeX processes.
private actor PNGWorkerSlots {
    private var running: Set<String> = []

    func perform(_ key: String, work: () async throws -> URL) async throws -> URL {
        while running.count >= 2 || running.contains(key) {
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        running.insert(key)
        defer { running.remove(key) }
        return try await work()
    }
}

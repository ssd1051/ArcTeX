import AppKit
import ImageIO
import PDFKit

@MainActor
func runAssetLoaderTests() async throws {
    let fm = FileManager.default
    let base = Portable.temp.appendingPathComponent("ArcTeX asset \(UUID())")
    let root = base.appendingPathComponent("论文")
    let folder = root.appendingPathComponent("图 片")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    try await testPDFAndImages(root, folder)
    try await testVectorAssets(root, folder)
    try await testBlockedAssets(root, folder)
    try await testAssetLanguages(root, folder)
}

private func assetBitmap(_ type: String, width: Int = 96, height: Int = 48, orientation: Int = 1) throws -> Data {
    let bytes = NSMutableData()
    guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let target = CGImageDestinationCreateWithData(bytes, type as CFString, 1, nil) else {
        throw CheckFailure(message: "无法生成插图")
    }
    canvas.setFillColor(red: 0, green: 0.5, blue: 1, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = canvas.makeImage() else { throw CheckFailure(message: "创建预览图失败") }
    CGImageDestinationAddImage(target, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    try check(CGImageDestinationFinalize(target), "无法编码插图")
    return bytes as Data
}

private func sampleAssetPDF() throws -> Data {
    let bytes = NSMutableData()
    guard let sink = CGDataConsumer(data: bytes as CFMutableData),
          let canvas = CGContext(consumer: sink, mediaBox: nil, nil) else {
        throw CheckFailure(message: "无法创建 PDF 资源")
    }
    for width in [200, 300] {
        var box = CGRect(x: 0, y: 0, width: width, height: 150)
        canvas.beginPage(mediaBox: &box)
        canvas.fill(box.insetBy(dx: 8, dy: 8))
        canvas.endPage()
    }
    canvas.closePDF()
    return bytes as Data
}

@MainActor
private func assetSize(_ file: URL, root: URL) async throws -> CGSize {
    let document = try await AssetLoader.load(file, root: root)
    try check(document.pageCount == 1 && !document.isLocked, "普通图片只显示一页")
    guard let first = document.page(at: 0) else { throw CheckFailure(message: "图片为空") }
    return first.bounds(for: .mediaBox).size
}

@MainActor
private func testPDFAndImages(_ root: URL, _ folder: URL) async throws {
    let pdf = folder.appendingPathComponent("两页.PDF")
    let bytes = try sampleAssetPDF()
    try bytes.write(to: pdf)
    let loaded = try await AssetLoader.load(pdf, root: root)
    try check(loaded.pageCount == 2 && loaded.page(at: 1)?.bounds(for: .mediaBox).width == 300,
              "保留 PDF 的页数和各页原始尺寸")
    try check(try Data(contentsOf: pdf) == bytes, "预览不改变原 PDF")
    for (suffix, angle) in [("png", 1), ("JPG", 1), ("jpeg", 6)] {
        let file = folder.appendingPathComponent("插图.\(suffix)")
        let image = try assetBitmap(suffix == "png" ? "public.png" : "public.jpeg", orientation: angle)
        try image.write(to: file)
        let size = try await assetSize(file, root: root)
        let target: CGFloat = angle == 6 ? 0.5 : 2
        try check(abs(size.width / size.height - target) < 0.02, "保留比例和 EXIF 方向 \(suffix) \(size)")
        try check(try Data(contentsOf: file) == image, "预览不重写图片")
    }
    let large = folder.appendingPathComponent("large.png")
    try assetBitmap("public.png", width: 8192, height: 256).write(to: large)
    let preview = try await assetSize(large, root: root)
    try check(preview.width <= 4096 && abs(preview.width / preview.height - 32) < 0.1, "大图等比缩小")
    try check(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 5, "不创建预览文件")
    let task = Task { @MainActor in _ = try await AssetLoader.load(large, root: root) }
    task.cancel()
    do { try await task.value; throw CheckFailure(message: "未取消过期图片请求") } catch is CancellationError {}
}

@MainActor
private func testVectorAssets(_ root: URL, _ folder: URL) async throws {
    let svg = folder.appendingPathComponent("chart.svg")
    let graphic = #"""
    <?xml version="1.0" encoding="utf-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 180 90" width="180" height="90">
      <rect width="180" height="90" fill="#254777"/>
      <circle cx="36" cy="45" r="18" style="fill: #dddddd"/>
    </svg>
    """#
    try Data(graphic.utf8).write(to: svg)
    let size = try await assetSize(svg, root: root)
    try check(abs(size.width / size.height - 2) < 0.02, "内嵌静态 SVG 可预览")
    let gradient = #"""
    <svg xmlns="http://www.w3.org/2000/svg" width="120" height="60">
      <defs><linearGradient id="shade"><stop offset="0" stop-color="#102030"/></linearGradient></defs>
      <rect width="120" height="60" fill="url(#shade)"/>
    </svg>
    """#
    try Data(gradient.utf8).write(to: svg)
    let local = try await assetSize(svg, root: root)
    try check(abs(local.width / local.height - 2) < 0.02, "Static SVG can reference a local gradient")
    let eps = folder.appendingPathComponent("preview.eps")
    let header = "%!PS-Adobe-3.0 EPSF-3.0\n%%BeginPreview: 24 12 1 12\n"
    let epsi = header + String(repeating: "% 000fff\n", count: 12) + "%%EndPreview\n%%EOF\n"
    try Data(epsi.utf8).write(to: eps)
    let mono = try await assetSize(eps, root: root)
    try check(mono.width == 24 && mono.height == 12, "仅读取 EPSI 缩略图")
    let malformed = epsi.replacingOccurrences(of: "24 12 1 12", with: "24 junk 12 1 12")
    try Data(malformed.utf8).write(to: eps)
    try await rejectAsset(eps, root: root)
    let tiff = try assetBitmap("public.tiff")
    var binary = Data([0xc5, 0xd0, 0xd3, 0xc6]) + Data(repeating: 0, count: 26)
    binary[20] = 30
    for i in 0..<4 { binary[24 + i] = UInt8(truncatingIfNeeded: tiff.count >> (8 * i)) }
    binary.append(tiff)
    try binary.write(to: eps)
    let color = try await assetSize(eps, root: root)
    try check(color.width / color.height == 2, "提取 EPS 内嵌 TIFF")
    try Data(binary.prefix(31)).write(to: eps)
    try await rejectAsset(eps, root: root)
    try Data((header + "% FA\n%%EndPreview\n").utf8).write(to: eps)
    try await rejectAsset(eps, root: root)
}

@MainActor
private func rejectAsset(_ file: URL, root: URL) async throws {
    do {
        _ = try await AssetLoader.load(file, root: root)
        throw CheckFailure(message: "预览未拦截 \(file.lastPathComponent)")
    } catch let issue as UserIssue {
        try check(!issue.localizedDescription.isEmpty, "不可预览时显示提示")
    }
}

@MainActor
private func testBlockedAssets(_ root: URL, _ folder: URL) async throws {
    let fm = FileManager.default
    let svg = folder.appendingPathComponent("bad.svg")
    for fragment in ["<rect width='10' height='10' style='animation: spin 1s'/>",
                     "<rect width='10' height='10' style='transition: fill 2s'/>",
                     "<rect style='fill:url(../figure.svg#shade)'/>",
                     "<script>alert(1)</script>", "<image href='file:///x.png'/>",
                     "<use href='//example.org/other.svg#one'/>", "<a onclick='show()'/>",
                     "<path d='M0 0' style='fill: url(https://example.org/test)'/>",
                     "<rect fill='u&#114;l(external.svg#x)'/>", "<style>@import 'x.css';</style>",
                     "<foreignObject/>", "<g onload='foo()'/>", "<svg xml:base='https://x.org/'/>"] {
        try Data("<svg xmlns='http://www.w3.org/2000/svg'>\(fragment)</svg>".utf8).write(to: svg)
        try await rejectAsset(svg, root: root)
    }
    for text in ["<!DOCTYPE svg [<!ENTITY secret SYSTEM 'file:///hidden'>]><svg>&secret;</svg>",
                 "<?xml-stylesheet href='sheet.css'?><svg/>", "<svg><rect>", "<html/>"] {
        try Data(text.utf8).write(to: svg)
        try await rejectAsset(svg, root: root)
    }
    for (name, bytes) in [("invalid.jpg", try assetBitmap("public.png")), ("zero.png", Data()),
                          ("data.pdf", Data("invalid".utf8)), ("main.tex", Data("text".utf8)),
                          ("no-thumb.eps", Data("%!PS-Adobe-3.0 EPSF-3.0\nshowpage".utf8))] {
        let file = folder.appendingPathComponent(name)
        try bytes.write(to: file)
        try await rejectAsset(file, root: root)
    }
    let outside = root.deletingLastPathComponent().appendingPathComponent("outside.png")
    try assetBitmap("public.png").write(to: outside)
    let symbolic = folder.appendingPathComponent("symbolic.png")
    try fm.createSymbolicLink(at: symbolic, withDestinationURL: outside)
    let hard = folder.appendingPathComponent("hard.png")
    try fm.linkItem(at: outside, to: hard)
    let parent = root.appendingPathComponent("other")
    try fm.createSymbolicLink(at: parent, withDestinationURL: folder)
    for item in [outside, symbolic, hard, parent.appendingPathComponent("插图.png"),
                 folder.appendingPathComponent("gone.pdf"), URL(string:"https://example.org/ignore.png")!] {
        try await rejectAsset(item, root: root)
    }
}

@MainActor
private func testAssetLanguages(_ root: URL, _ folder: URL) async throws {
    let file = folder.appendingPathComponent("unreadable.pdf")
    try Data("invalid".utf8).write(to: file)
    let previous = InterfaceLanguage.current
    defer { InterfaceLanguage.activate(previous) }
    for language in InterfaceLanguage.allCases {
        InterfaceLanguage.activate(language)
        do {
            _ = try await AssetLoader.load(file, root: root)
            throw CheckFailure(message: "Invalid PDF should be rejected")
        } catch let issue as UserIssue {
            let expected = language == .english ? "Could not read the PDF" : "无法读取 PDF"
            try check(issue.localizedDescription.contains(expected) && !issue.localizedDescription.contains(file.path),
                      "Preview errors are localized without disclosing local paths")
        }
    }
}

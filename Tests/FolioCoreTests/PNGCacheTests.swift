import CoreGraphics
import Foundation
import ImageIO

private func syntheticPNG(red: CGFloat) throws -> Data {
    guard let canvas = CGContext(data: nil, width: 160, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CheckFailure(message: "无法创建测试画布") }
    canvas.clear(CGRect(x: 0, y: 0, width: 160, height: 96))
    canvas.setFillColor(red: red, green: 0.2, blue: 0.35, alpha: 0.5)
    canvas.fill(CGRect(x: 40, y: 24, width: 80, height: 48))
    let bytes = NSMutableData()
    guard let picture = canvas.makeImage(),
          let target = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)
    else { throw CheckFailure(message: "无法创建测试 PNG") }
    CGImageDestinationAddImage(target, picture, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
    try check(CGImageDestinationFinalize(target), "测试 PNG 编码")
    return bytes as Data
}

private func checkWrappedPNG(_ file: URL) throws {
    guard let pdf = CGPDFDocument(file as CFURL), let page = pdf.page(at: 1),
          let canvas = CGContext(data: nil, width: 160, height: 96, bitsPerComponent: 8, bytesPerRow: 640,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CheckFailure(message: "缓存图不是单页 PDF") }
    let box = page.getBoxRect(.mediaBox)
    try check(pdf.numberOfPages == 1 && abs(box.width-80) < 0.1 && abs(box.height-48) < 0.1,
              "保留 PNG 的物理尺寸与 DPI，实际 \(box)")
    let rect = CGRect(x: 0, y: 0, width: 160, height: 96)
    canvas.clear(rect)
    canvas.concatenate(page.getDrawingTransform(.mediaBox, rect: rect, rotate: 0, preserveAspectRatio: true))
    canvas.drawPDFPage(page)
    guard let pixels = canvas.data?.assumingMemoryBound(to: UInt8.self) else { throw CheckFailure(message: "测试图渲染失败") }
    let center = 48*640 + 80*4
    try check(pixels[3] == 0 && (125...130).contains(pixels[center+3]), "保留透明及半透明像素")
    try check((122...130).contains(pixels[center]), "保留颜色")
}

func runPNGCacheTests() async throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("Folio PNG \(UUID())")
    defer { try? fm.removeItem(at: root) }
    guard let binary = TeXEngine.executable else { throw CheckFailure(message: "测试需要 Tectonic") }
    let data = try syntheticPNG(red: 1)
    let cache = root.appendingPathComponent("图片 缓存")
    async let a = PNGCache.wrapped(data, binary: binary, cache: cache)
    async let b = PNGCache.wrapped(data, binary: binary, cache: cache)
    let (first, second) = try await (a, b)
    try check(first == second, "并发缓存同一幅图只能产生一个结果")
    try checkWrappedPNG(first)
    let created = try first.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    let reused = try await PNGCache.wrapped(data, binary: binary, cache: cache)
    let again = try reused.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    try check(first == reused && again == created, "命中缓存不再启动包装")
    let changed = try await PNGCache.wrapped(syntheticPNG(red: 0), binary: binary, cache: cache)
    try check(first != changed, "内容变化必须重建图片缓存")
    try Data("broken".utf8).write(to: first)
    try checkWrappedPNG(try await PNGCache.wrapped(data, binary: binary, cache: cache))
    var oversized = data
    oversized[16] = 0x7f
    for bad in [Data(), Data(repeating: 0, count: 40), oversized, data.prefix(35)] {
        do { _ = try await PNGCache.wrapped(bad, binary: binary, cache: cache) }
        catch { continue }
        try check(false, "禁用无效图片和超大尺寸")
    }
    let task = Task { try await PNGCache.wrapped(data, binary: binary, cache: cache) }
    task.cancel()
    do { _ = try await task.value; try check(false, "取消后不应继续包装") }
    catch is CancellationError {}
    try await checkWorkerCancellation(data: data, cache: cache, root: root)
    let symlink = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: symlink, withDestinationURL: cache)
    do { _ = try await PNGCache.wrapped(data, binary: binary, cache: symlink) }
    catch { return }
    try check(false, "不接受符号链接缓存目录")
}

private func checkWorkerCancellation(data: Data, cache: URL, root: URL) async throws {
    let fake = root.appendingPathComponent("local-test-binary")
    let signal = root.appendingPathComponent("entered")
    let source = #"""
    #!/bin/sh
    set -eu
    [ "$*" = "--untrusted -C --reruns 0 page.tex" ]
    test -s image.png && test -s page.tex
    pwd > "$(dirname "$0")/entered"
    exec /bin/sleep 30
    """#
    try Data(source.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
    let job = Task { try await PNGCache.wrapped(data, binary: fake, cache: cache) }
    defer { job.cancel() }
    for _ in 0..<150 {
        if let bytes = try? Data(contentsOf: signal), !bytes.isEmpty { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    let directory = try String(contentsOf: signal, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    try check(directory.contains("Folio-PNG-"), "缓存包装必须在隔离的临时目录内执行")
    job.cancel()
    do { _ = try await job.value; try check(false, "取消应终止正在运行的进程") }
    catch is CancellationError {}
    try check(!FileManager.default.fileExists(atPath: directory), "取消后清理临时目录")
}

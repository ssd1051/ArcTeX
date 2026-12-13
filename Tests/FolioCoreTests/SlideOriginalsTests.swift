import CoreGraphics
import Foundation

func runSlideOriginalsTests() throws {
    let fm = FileManager.default
    let base = Portable.temp.appendingPathComponent("originals-\(UUID())")
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let root = base.appendingPathComponent("论文")
    let directory = base.appendingPathComponent("cache/entries")
    let cache = SlideOriginals(root: root, storage: directory)
    let link = try originalLink()
    let first = try originalPage(width: 121)
    try check(try cache.read(link) == nil, "首次使用缓存为空")
    try cache.remove(link)
    try check(!fm.fileExists(atPath: directory.path), "读取、删除不创建缓存")
    try cache.save(first, for: link)
    try check(try cache.read(link) == first, "可还原完整的 PDF")
    try check(try cache.read(link.pausing(true)) == first, "暂停不影响原图")
    try check(try cache.read(originalLink(page: 2)) == first, "移动页序仍能恢复")
    try check(try cache.read(originalLink(id: 11)) == nil, "相同文件但非同一页")
    try check(try cache.read(originalLink(deck: "/tmp/moved.pptx")) == nil, "其他演示稿")
    try check(try cache.read(originalLink(path: "figures/other.pdf")) == nil, "不同插图")
    let other = SlideOriginals(root: base, storage: directory)
    try check(try other.read(link) == nil, "同名插图按项目隔离")
    let newer = try originalLink(checksum: "b")
    let second = try originalPage(width: 247)
    try check(try cache.read(newer) == nil, "裁后指纹改变，旧缓存无效")
    try cache.save(second, for: newer)
    let reopened = SlideOriginals(root: root, storage: directory)
    try check(try reopened.read(newer) == second, "重新打开可扩大选区")
    try check(try reopened.read(link) == nil, "仅保留最新原稿")
    try rejectOriginal { try reopened.save(Data(), for: newer) }
    try rejectOriginal { try reopened.save(originalPage(width: 100, count: 2), for: newer) }
    try check(try reopened.read(newer) == second, "无效输入不会覆盖有效缓存")
    let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    try check(files.count == 1, "仅保留一份原图且无临时文件")
    try originalCacheSafety(cache: reopened, link: newer, file: files[0], pdf: second, base: base)
}

private func originalCacheSafety(cache: SlideOriginals, link: FigureLink, file: URL, pdf: Data, base: URL) throws {
    let fm = FileManager.default
    let info = try fm.attributesOfItem(atPath: file.path)
    try check((info[.posixPermissions] as? NSNumber)?.intValue == 0o600, "缓存只有本人可读写")
    let data = try Data(contentsOf: file)
    try check(data.count < pdf.count + 256, "不把 PDF 复制到 JSON 或多份元数据中")
    try check(data.range(of: Data(link.slide.deckPath.utf8)) == nil, "不写入源演示文稿路径")
    let modified = data.dropLast() + Data([0])
    try modified.write(to: file)
    try check(try cache.read(link) == nil, "缓存被修改时不能采用")
    try Data([1,2,3]).write(to: file)
    try check(try cache.read(link) == nil, "缓存截断后不可用")
    try cache.save(pdf, for: link)
    let alias = base.appendingPathComponent("alias")
    try fm.linkItem(at: file, to: alias)
    try check(try cache.read(link) == nil, "硬链接不可读取")
    try rejectOriginal { try cache.save(pdf, for: link) }
    try fm.removeItem(at: file)
    try fm.createSymbolicLink(at: file, withDestinationURL: alias)
    try check(try cache.read(link) == nil, "不读取缓存软链接")
    try rejectOriginal { try cache.save(pdf, for: link) }
    try check(try Data(contentsOf: alias) == data, "外部文件不变")
    try fm.removeItem(at: file)
    try cache.save(pdf, for: link)
    try cache.remove(link)
    try check(try cache.read(link) == nil && !fm.fileExists(atPath: file.path), "移除后原图不可用")
    let nested = base.appendingPathComponent("nested")
    try fm.createSymbolicLink(at: nested, withDestinationURL: file.deletingLastPathComponent())
    let unsafe = SlideOriginals(root: base, storage: nested.appendingPathComponent("child"))
    try rejectOriginal { try unsafe.save(pdf, for: link) }
    try check(!fm.fileExists(atPath: nested.appendingPathComponent("child").path), "软链接父目录以外不创建文件")
}

private func originalLink(id: Int = 7, page: Int = 1, deck: String = "/tmp/测试.pptx",
                          path: String = "figures/slide-12345678-a.pdf", checksum: String = "a") throws -> FigureLink {
    let slide = try SlideLink(deckPath: deck, slideID: id, title: "测试.pptx", initialPage: page)
    return FigureLink(path: path, source: "main.tex", slide: slide, paused: false,
                      checksum: String(repeating: checksum, count: 64))
}

private func originalPage(width: CGFloat, count: Int = 1) throws -> Data {
    let output = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: width, height: 131)
    guard let destination = CGDataConsumer(data: output as CFMutableData),
          let pdf = CGContext(consumer: destination, mediaBox: &box, nil) else {
        throw CheckFailure(message: "不能创建原始幻灯片")
    }
    for _ in 0..<count {
        pdf.beginPDFPage(nil)
        pdf.fill(box.insetBy(dx: 20, dy: 20))
        pdf.endPDFPage()
    }
    pdf.closePDF()
    return output as Data
}

private func rejectOriginal(_ block: () throws -> Void) throws {
    do { try block() } catch { return }
    throw CheckFailure(message: "缓存未拒绝不安全的写入或无效 PDF")
}

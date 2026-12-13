import CoreGraphics
import Foundation

private func previewPDF(_ width: CGFloat) throws -> Data {
    let output = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: width, height: 200)
    guard let sink = CGDataConsumer(data: output as CFMutableData),
          let pdf = CGContext(consumer: sink, mediaBox: &box, nil) else {
        throw CheckFailure(message: "不能生成 PDF 样本")
    }
    pdf.beginPDFPage(nil)
    pdf.fill(CGRect(x: 0, y: 0, width: width / 2, height: 100))
    pdf.endPDFPage()
    pdf.closePDF()
    return output as Data
}

private func previewRejected(_ operation: () throws -> URL) throws {
    do { _ = try operation() }
    catch { return }
    throw CheckFailure(message: "无效的 PDF 或入口未被拒绝")
}

func runPreviewStoreTests() throws {
    let fm = FileManager.default
    let root = Portable.temp.appendingPathComponent("论文 \(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let storage = root.appendingPathComponent("records")
    let main = root.appendingPathComponent("论文 v2.tex")
    try Data("text".utf8).write(to: main)
    let a = try previewPDF(120)
    let b = try previewPDF(180)
    let store = PreviewStore(main: main, storage: storage)
    try previewRejected { try store.save(Data()) }
    try previewRejected { try store.save(Data("%PDF-broken".utf8)) }
    try previewRejected { try PreviewStore(main: storage, storage: storage).save(a) }
    try check(store.lastPreview() == nil, "初次打开不装载未知输出")
    let primary = try store.save(a)
    try check(primary.lastPathComponent == "论文 v2.pdf", "优先同名 PDF")
    let reopened = PreviewStore(main: main, storage: storage)
    try check(reopened.lastPreview()?.data == a, "重开可立即显示经过验证的上次 PDF")
    try check(try reopened.save(b) == primary, "重启后复用已生成的 PDF")
    try check(try Data(contentsOf: primary) == b, "PDF 更新写入磁盘")
    try check(try store.save(b) == primary, "连续保存复用同一地址")
    try a.write(to: primary)
    try check(reopened.lastPreview() == nil, "外部改动后不直接显示旧记录")
    let other = try reopened.save(b)
    try check(other.lastPathComponent == "论文 v2-ArcTeX.pdf", "手动变更后自动改名")
    try check(try Data(contentsOf: primary) == a, "保护外部改动")
    try check(try reopened.save(a) == other, "后备文件继续自动保存")
    let hard = root.appendingPathComponent("hard.pdf")
    try fm.linkItem(at: other, to: hard)
    let third = try reopened.save(b)
    try check(third.lastPathComponent == "论文 v2-ArcTeX-2.pdf", "跳过硬链接")
    try check(try Data(contentsOf: hard) == a && Data(contentsOf: other) == a, "不能修改硬链接")
    try fm.removeItem(at: third)
    try fm.createSymbolicLink(at: third, withDestinationURL: hard)
    try check(reopened.lastPreview() == nil, "不预载符号链接")
    let fourth = try reopened.save(b)
    try check(try fm.destinationOfSymbolicLink(atPath: third.path) == hard.path, "不能替换符号链接")
    try check(fourth != third, "遇到符号链接须换名")
    let unknown = root.appendingPathComponent("other.tex")
    try Data().write(to: unknown)
    let existing = root.appendingPathComponent("other.pdf")
    try a.write(to: existing)
    let output = try PreviewStore(main: unknown, storage: storage).save(b)
    try check(output.lastPathComponent == "other-ArcTeX.pdf", "未知同名文件不能接管")
    let legacy = root.appendingPathComponent("other-FolioTeX.pdf")
    try fm.moveItem(at: output, to: legacy)
    let upgraded = PreviewStore(main: unknown, storage: storage)
    try check(try upgraded.save(a) == legacy, "升级后沿用已记录的旧版备选 PDF")
    try check(try Data(contentsOf: legacy) == a, "原路径已更新")
    try b.write(to: legacy)
    try check(try upgraded.save(a) == output, "旧版备选 PDF 被手动编辑后改用新名称")
    try check(try Data(contentsOf: legacy) == b, "保护外部编辑的旧版输出")
    try check(try Data(contentsOf: existing) == a, "不能修改已有 PDF")
    try check(try Data(contentsOf: main) == Data("text".utf8), "源文件不能改变")
    try check(try fm.contentsOfDirectory(atPath: storage.path).count == 2, "每个入口独立记录")
    try check(try !fm.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".tmp") }, "临时文件清理")
}

#if PREVIEW_STORE_CHECK
@main struct PreviewStoreRunner {
    static func main() throws { try runPreviewStoreTests(); print("Preview store tests passed") }
}
#endif

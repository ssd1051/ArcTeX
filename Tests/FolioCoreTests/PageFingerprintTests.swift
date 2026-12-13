import Foundation

// Deterministic fixtures vary one attribute at a time, including two exports
// whose only difference is the PDF metadata /CreationDate.
private func fingerPage(date: String = "20261213120000", width: Int = 960, rotation: Int = 0,
                        label: String = "A", point: Bool = false, count: Int = 1,
                        cropWidth: Int? = nil) -> Data {
    let mark = point ? "0 0 1 rg 460 100 0.5 0.5 re f" : ""
    let stream = "BT /F1 3 Tf 40 230 Td (\(label)) Tj ET\n\(mark)\n"
    let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) 540] /Rotate \(rotation) " +
        "/CropBox [0 0 \(cropWidth ?? width) 540] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>"
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [\(count == 1 ? "3 0 R" : "3 0 R 7 0 R")] /Count \(count) >>",
        page,
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)endstream",
        "<< /CreationDate (D:\(date)) >>"
    ] + (count == 2 ? [page] : [])
    var file = "%PDF-1.4\n"
    var records = "0000000000 65535 f \n"
    for (index, object) in objects.enumerated() {
        records += String(format: "%010d 00000 n \n", file.utf8.count)
        file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
    }
    let xref = file.utf8.count
    let size = objects.count + 1
    file += "xref\n0 \(size)\n\(records)trailer\n<< /Size \(size) /Root 1 0 R /Info 6 0 R >>\n"
    return Data((file + "startxref\n\(xref)\n%%EOF\n").utf8)
}

func runPageFingerprintTests() throws {
    let doc = fingerPage()
    let timestamp = fingerPage(date: "20261213120500")
    try check(doc != timestamp, "测试需包含不同的时间戳")
    let fingerprint = try PageFingerprint.digest(doc)
    try check(fingerprint.count == 64 && fingerprint.allSatisfy(\.isHexDigit), "返回 SHA-256 十六进制")
    try check(try PageFingerprint.digest(timestamp) == fingerprint, "仅修改元数据不得触发更新")
    for (data, message) in [(fingerPage(label: "B"), "3 磅文字"), (fingerPage(point: true), "半磅图元"),
                            (fingerPage(width: 961), "页面大小"), (fingerPage(rotation: 90), "页面旋转"),
                            (fingerPage(cropWidth: 950), "页面裁切")] {
        try check(try PageFingerprint.digest(data) != fingerprint, "应检测到\(message)变化")
    }
    try check(try PageFingerprint.digest(fingerPage(width: 14000)).count == 64, "超宽 PDF 缩放处理")
    for data in [Data(), Data("not a PDF".utf8), fingerPage(count: 2)] {
        do { _ = try PageFingerprint.digest(data) }
        catch {
            try check(error.localizedDescription.contains("PDF"), "无效输入需要中文诊断")
            continue
        }
        throw CheckFailure(message: "不接受损坏或多页的 PDF")
    }
}

#if FINGERPRINT_STANDALONE
@main private struct TestFingerprint {
    static func main() throws { try runPageFingerprintTests() }
}
#endif

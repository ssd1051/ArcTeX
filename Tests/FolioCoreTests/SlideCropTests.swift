import CoreGraphics
import Foundation
import PDFKit

func runSlideCropTests() throws {
    try cropCoordinates()
    try cropAutomaticBounds()
    try cropPageRotations()
    try cropRejectsInvalidData()
}

private func expectCropFailure(_ block: () throws -> Void) throws {
    do { try block() } catch { return }
    throw CheckFailure(message: "无效的裁切范围或文稿未被拒绝")
}

private func cropCoordinates() throws {
    let selection = try SlideCrop(CGRect(x: 0.1, y: 0.25, width: 0.3, height: 0.75))
    let record = try JSONEncoder().encode(selection)
    try check(try JSONDecoder().decode(SlideCrop.self, from: record) == selection, "坐标保存和载入")
    let drift = CGRect(x: -1e-12, y: 0, width: 1.000000000002, height: 1)
    try check(try SlideCrop(drift) == .full, "校正浮点误差")
    for rect in [CGRect.zero, .null, .infinite, CGRect(x: 0.1, y: 0.2, width: 0.91, height: 0.7),
                 CGRect(x: 0, y: -0.1, width: 1, height: 1), CGRect(x: 0.9, y: 0, width: -0.3, height: 1),
                 CGRect(x: 0, y: CGFloat.nan, width: 1, height: 1)] {
        try expectCropFailure { _ = try SlideCrop(rect) }
    }
    for json in [#"{"x":0,"y":0,"width":0,"height":0.5}"#, #"{"x":0,"y":1,"width":0.5,"height":1}"#, "{}"] {
        try expectCropFailure { _ = try JSONDecoder().decode(SlideCrop.self, from: Data(json.utf8)) }
    }
}

private func cropAutomaticBounds() throws {
    let blank = try SlideCropEngine.preview(cropFixture(ink: ""))
    try check(blank.suggested == .full && blank.image.width == 1600 && blank.image.height == 800, "全白页保留整页")
    let edge = try SlideCropEngine.preview(cropFixture(ink: "0.7 g 101 492 5 7 re f"))
    try check(edge.suggested.rect.origin == .zero, "靠近左上边缘时钳制外扩范围")
    let color = try SlideCropEngine.preview(cropFixture(ink: "0.8 0.7 1 rg 100 100 800 400 re f"))
    try check(color.suggested == .full, "彩色背景保留整页")
    let thin = try SlideCropEngine.preview(cropFixture(ink: "0.97 g 250 310 200 0.5 re f"))
    try check(thin.suggested != .full && thin.suggested.rect.height > 0.025, "浅色细线应被检测")
}

private func cropPageRotations() throws {
    // Upper left is the origin in the visible, rotated CropBox.
    let bounds = [CGRect(x: 200, y: 160, width: 400, height: 160),
                  CGRect(x: 480, y: 200, width: 160, height: 400),
                  CGRect(x: 1000, y: 480, width: 400, height: 160),
                  CGRect(x: 160, y: 1000, width: 160, height: 400)]
    for (i, ink) in bounds.enumerated() {
        let raw = cropFixture(rotation: i * 90)
        let preview = try SlideCropEngine.preview(raw)
        let width = CGFloat(preview.image.width), height = CGFloat(preview.image.height)
        let pixels = preview.suggested.rect.applying(CGAffineTransform(scaleX: width, y: height))
        try approximatelyEqual(pixels, ink.insetBy(dx: -10, dy: -10), "旋转 \(90 * i) 度的预选框")
        let result = try SlideCropEngine.apply(preview.suggested, to: raw)
        guard let pdf = PDFDocument(data: result), let page = pdf.page(at: 0) else {
            throw CheckFailure(message: "无法打开裁切结果")
        }
        try check(pdf.pageCount == 1 && page.string?.contains("Vector") == true, "保留可选中文本")
        let expected = CGRect(x: 0, y: 0, width: pixels.width / 2, height: pixels.height / 2)
        try approximatelyEqual(page.bounds(for: .mediaBox), expected, "输出介质尺寸")
        try approximatelyEqual(page.bounds(for: .cropBox), expected, "输出裁切尺寸")
        let next = try SlideCropEngine.preview(result)
        try check(next.suggested.rect.minX < 0.05 && next.suggested.rect.maxX > 0.95 &&
                  next.suggested.rect.minY < 0.05 && next.suggested.rect.maxY > 0.95, "裁切后不裁错区域")
        let corner = try SlideCrop(CGRect(x: 0, y: 0, width: 0.05, height: 0.05))
        let excluded = try SlideCropEngine.apply(corner, to: raw)
        try check(try SlideCropEngine.preview(excluded).suggested == .full, "选中空白角落后不应有残留")
        try check(try SlideCropEngine.apply(.full, to: raw) == raw, "整页不重写 PDF")
    }
}

private func approximatelyEqual(_ actual: CGRect, _ expected: CGRect, _ message: String) throws {
    let offsets = [actual.minX - expected.minX, actual.minY - expected.minY,
                   actual.maxX - expected.maxX, actual.maxY - expected.maxY]
    try check(offsets.allSatisfy { abs($0) < 1.1 }, "\(message) 实际 \(actual)，期望 \(expected)")
}

private func cropRejectsInvalidData() throws {
    for bytes in [Data(), Data("image".utf8), cropFixture(twoPages: true)] {
        try expectCropFailure { _ = try SlideCropEngine.preview(bytes) }
        try expectCropFailure { _ = try SlideCropEngine.apply(.full, to: bytes) }
    }
}

// The blue rectangle sits towards the upper left inside an offset 800 × 400 crop.
// The gray mark at the bottom-left of the larger MediaBox must be ignored.
private func cropFixture(rotation: Int = 0, ink: String? = nil, twoPages: Bool = false) -> Data {
    let drawing = ink ?? "0.3 0.5 1 rg 200 340 200 80 re f\n0 g BT /F1 20 Tf 220 370 Td (Vector) Tj ET"
    let stream = "0.5 g 10 10 10 10 re f\n\(drawing)\n"
    let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1000 700] /Rotate \(rotation) " +
        "/CropBox [100 100 900 500] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>"
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [\(twoPages ? "3 0 R 6 0 R" : "3 0 R")] /Count \(twoPages ? 2 : 1) >>",
        page, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)endstream"
    ] + (twoPages ? [page] : [])
    var file = "%PDF-1.4\n"
    var records = "0000000000 65535 f \n"
    for (index, object) in objects.enumerated() {
        records += String(format: "%010d 00000 n \n", file.utf8.count)
        file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
    }
    let xref = file.utf8.count
    let size = objects.count + 1
    file += "xref\n0 \(size)\n\(records)trailer\n<< /Size \(size) /Root 1 0 R >>\n"
    return Data((file + "startxref\n\(xref)\n%%EOF\n").utf8)
}

#if SLIDE_CROP_STANDALONE
@main private struct TestSlideCrop {
    static func main() throws {
        do {
            try runSlideCropTests()
            if CommandLine.arguments.count > 1 {
                let dir = URL(fileURLWithPath: CommandLine.arguments[1])
                for rotation in [0, 90, 180, 270] {
                    let source = cropFixture(rotation: rotation)
                    let preview = try SlideCropEngine.preview(source)
                    let cropped = try SlideCropEngine.apply(preview.suggested, to: source)
                    try cropped.write(to: dir.appendingPathComponent("cut-\(rotation).pdf"))
                }
            }
            print("PASS  Slide crop tests")
        } catch { print("FAIL", error); exit(1) }
    }
}
#endif

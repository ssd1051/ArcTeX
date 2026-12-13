import CoreGraphics
import Foundation

/// Fractions of the visible, rotated slide, with (0,0) at the upper left.
struct SlideCrop: Codable, Hashable, Sendable {
    private let x: CGFloat
    private let y: CGFloat
    private let width: CGFloat
    private let height: CGFloat

    static let full = SlideCrop(valid: CGRect(x: 0, y: 0, width: 1, height: 1))
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    private init(valid rect: CGRect) {
        x = rect.origin.x
        y = rect.origin.y
        width = rect.size.width
        height = rect.size.height
    }

    init(_ rect: CGRect) throws {
        let tolerance: CGFloat = 1e-9
        guard [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].allSatisfy(\.isFinite),
              rect.size.width > 0, rect.size.height > 0,
              rect.minX >= -tolerance, rect.minY >= -tolerance,
              rect.maxX <= 1 + tolerance, rect.maxY <= 1 + tolerance else {
            throw CropFailure.invalidRange
        }
        let clipped = rect.intersection(Self.full.rect)
        guard !clipped.isEmpty else { throw CropFailure.invalidRange }
        self.init(valid: clipped)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(CGRect(x: values.decode(CGFloat.self, forKey: .x),
                             y: values.decode(CGFloat.self, forKey: .y),
                             width: values.decode(CGFloat.self, forKey: .width),
                             height: values.decode(CGFloat.self, forKey: .height)))
    }
}

struct CropPreview: Sendable {
    let image: CGImage
    let suggested: SlideCrop
}

private enum CropFailure: LocalizedError {
    case invalidRange, invalidPage, render

    var errorDescription: String? {
        switch self {
        case .invalidRange: return L("Invalid crop area. Choose an area within the slide.", "裁切范围无效，请在幻灯片内重新选择。")
        case .invalidPage:
            return L(
                "Could not read the slide. Use an unencrypted, single-page PDF.",
                "无法读取幻灯片，请确认输入为未加密的单页 PDF。"
            )
        case .render: return L("Could not render the slide. Check the PDF page size.", "无法绘制幻灯片，请检查 PDF 页面尺寸。")
        }
    }
}

enum SlideCropEngine {
    private static let longestSide: CGFloat = 1600
    private static let padding = 10

    static func preview(_ bytes: Data) throws -> CropPreview {
        let source = try SlidePage(bytes)
        let scale = longestSide / max(source.size.width, source.size.height)
        let width = max(1, Int((source.size.width * scale).rounded()))
        let height = max(1, Int((source.size.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw CropFailure.render }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        source.draw(in: context, frame: frame)
        guard let image = context.makeImage() else { throw CropFailure.render }
        return CropPreview(image: image, suggested: try bounds(in: context))
    }

    /// Paint the original PDF operators into a new page. The preview bitmap is
    /// only for hit testing and whitespace detection, never for paper output.
    static func apply(_ crop: SlideCrop, to bytes: Data) throws -> Data {
        let source = try SlidePage(bytes)
        guard crop != .full else { return bytes }
        let rect = crop.rect
        let extent = source.size
        var target = CGRect(x: 0, y: 0, width: extent.width * rect.width, height: extent.height * rect.height)
        let frame = CGRect(x: -rect.minX * extent.width, y: -(1 - rect.maxY) * extent.height,
                           width: extent.width, height: extent.height)
        let output = NSMutableData()
        guard target.width > 0, target.height > 0,
              let sink = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: sink, mediaBox: &target, nil) else { throw CropFailure.render }
        context.beginPDFPage(nil)
        context.clip(to: target)
        source.draw(in: context, frame: frame)
        context.endPDFPage()
        context.closePDF()
        guard output.length > 0 else { throw CropFailure.render }
        return output as Data
    }

    private static func bounds(in context: CGContext) throws -> SlideCrop {
        guard let pixels = context.data else { throw CropFailure.render }
        let w = context.width, h = context.height
        var left = w, top = h, right = -1, bottom = -1
        // Core Graphics stores the first visible row first. Find both ends of
        // each non-white run without traversing solid interiors twice.
        for y in 0..<h {
            if y.isMultiple(of: 64) { try Task.checkCancellation() }
            let row = pixels.advanced(by: y * context.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            var first = 0
            while first < w, white(row + first * 4) { first += 1 }
            guard first < w else { continue }
            var last = w - 1
            while last > first, white(row + last * 4) { last -= 1 }
            left = min(left, first)
            right = max(right, last)
            top = min(top, y)
            bottom = y
        }
        guard right >= left else { return .full }
        let x = max(left - padding, 0), y = max(top - padding, 0)
        let maxX = min(right + 1 + padding, w), maxY = min(bottom + 1 + padding, h)
        return try SlideCrop(CGRect(x: CGFloat(x) / CGFloat(w), y: CGFloat(y) / CGFloat(h),
                                    width: CGFloat(maxX - x) / CGFloat(w), height: CGFloat(maxY - y) / CGFloat(h)))
    }

    private static func white(_ pixel: UnsafePointer<UInt8>) -> Bool {
        pixel[0] >= 252 && pixel[1] >= 252 && pixel[2] >= 252
    }
}

private struct SlidePage {
    let page: CGPDFPage
    let size: CGSize

    init(_ bytes: Data) throws {
        guard bytes.starts(with: "%PDF-".utf8), let source = CGDataProvider(data: bytes as CFData),
              let pdf = CGPDFDocument(source), pdf.isUnlocked, pdf.numberOfPages == 1,
              let page = pdf.page(at: 1), page.rotationAngle.isMultiple(of: 90) else {
            throw CropFailure.invalidPage
        }
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard [box.minX, box.minY, box.width, box.height].allSatisfy(\.isFinite),
              !box.isEmpty, max(box.width, box.height) >= 1 else { throw CropFailure.render }
        self.page = page
        size = page.rotationAngle.isMultiple(of: 180) ? box.size : CGSize(width: box.height, height: box.width)
    }

    func draw(in context: CGContext, frame: CGRect) {
        // Quartz may center a small page without upscaling it. Apply the scale
        // explicitly so every normalized coordinate maps to an actual pixel.
        let natural = CGRect(origin: .zero, size: size)
        context.translateBy(x: frame.minX, y: frame.minY)
        context.scaleBy(x: frame.width / size.width, y: frame.height / size.height)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: natural, rotate: 0, preserveAspectRatio: true))
        context.clip(to: page.getBoxRect(.cropBox))
        context.drawPDFPage(page)
    }
}

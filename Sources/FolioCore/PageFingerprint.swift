import CoreGraphics
import CryptoKit
import Foundation

/// Hash the rendered slide and its physical geometry. Export timestamps, object
/// numbers and compression change between PowerPoint saves without changing either.
enum PageFingerprint {
    private enum Failure: LocalizedError {
        case invalidPDF, render
        var errorDescription: String? {
            switch self {
            case .invalidPDF:
                return L(
                    "Could not read the slide. Check that the export is a valid, unencrypted, single-page PDF.",
                    "无法读取幻灯片。请确认导出的是有效、未加密的单页 PDF。"
                )
            case .render:
                return L(
                    "Could not render the slide PDF. Check its page size and try again.",
                    "无法绘制幻灯片 PDF，请检查页面尺寸后再试。"
                )
            }
        }
    }

    // A page uses at most 16 MiB of hash input even for huge source dimensions.
    private static let maxEdge: CGFloat = 2048

    static func digest(_ data: Data) throws -> String {
        guard data.starts(with: "%PDF-".utf8),
              let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider), document.isUnlocked, document.numberOfPages == 1,
              let page = document.page(at: 1) else { throw Failure.invalidPDF }
        let media = page.getBoxRect(.mediaBox)
        let crop = page.getBoxRect(.cropBox)
        let rotation = Int(page.rotationAngle)
        let geometry = [media.minX, media.minY, media.width, media.height,
                        crop.minX, crop.minY, crop.width, crop.height, CGFloat(rotation)]
        guard geometry.allSatisfy(\.isFinite), !media.isEmpty, !crop.isEmpty else { throw Failure.render }
        let context = try render(page, box: crop, rotated: !rotation.isMultiple(of: 180))
        guard let pixels = context.data else { throw Failure.render }

        var hash = SHA256()
        let bits = geometry.map { Double($0 == 0 ? 0 : $0).bitPattern.bigEndian }
        bits.withUnsafeBytes { hash.update(bufferPointer: $0) }
        withExtendedLifetime(context) {
            let bitmap = UnsafeRawBufferPointer(start: pixels, count: context.bytesPerRow * context.height)
            hash.update(bufferPointer: bitmap)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func render(_ page: CGPDFPage, box: CGRect, rotated: Bool) throws -> CGContext {
        let longest = max(box.width, box.height)
        let width = max(1, Int((maxEdge * ((rotated ? box.height : box.width) / longest)).rounded()))
        let height = max(1, Int((maxEdge * ((rotated ? box.width : box.height) / longest)).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.render }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(canvas)
        context.setShouldAntialias(true)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: canvas, rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
        context.drawPDFPage(page)
        context.flush()
        return context
    }
}

import CoreGraphics
import Foundation

/// One lazy document per picker. The PDF and its pages never leave the actor.
actor DeckThumbnails {
    private let pdf: Data
    private var document: CGPDFDocument?
    private let cache = NSCache<NSNumber, CGImage>()

    init(pdf: Data) {
        self.pdf = pdf
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 40
    }

    func image(at index: Int) throws -> CGImage {
        try Task.checkCancellation()
        let key = NSNumber(value: index)
        if let result = cache.object(forKey: key) { return result }
        if document == nil, !pdf.isEmpty, let source = CGDataProvider(data: pdf as CFData) {
            document = CGPDFDocument(source)
        }
        guard let document, document.isUnlocked, index >= 0, index < document.numberOfPages,
              let page = document.page(at: index + 1) else { throw SlideFailure.invalidPage }
        let image = try Self.render(page)
        try Task.checkCancellation()
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    private static func render(_ page: CGPDFPage) throws -> CGImage {
        let box = page.getBoxRect(.cropBox)
        guard !box.isEmpty, [box.minX, box.minY, box.width, box.height].allSatisfy(\.isFinite) else {
            throw SlideFailure.invalidPage
        }
        let rotated = !page.rotationAngle.isMultiple(of: 180)
        let longEdge = max(box.width, box.height)
        let width = max(1, Int((((rotated ? box.height : box.width) / longEdge) * 432).rounded()))
        let height = max(1, Int((((rotated ? box.width : box.height) / longEdge) * 432).rounded()))
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: rgb,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw SlideFailure.invalidPage }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(frame)
        canvas.interpolationQuality = .high
        canvas.concatenate(page.getDrawingTransform(.cropBox, rect: frame, rotate: 0, preserveAspectRatio: true))
        canvas.clip(to: box)
        canvas.drawPDFPage(page)
        guard let image = canvas.makeImage() else { throw SlideFailure.invalidPage }
        return image
    }
}

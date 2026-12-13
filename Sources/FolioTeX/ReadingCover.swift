import AppKit
import PDFKit

/// PDFKit's tiles are asynchronous. Paint the incoming *visible* pages once
/// while they arrive, with no white placeholder and no animation.
@MainActor
final class ReadingCover: NSView {
    private weak var reader: PaperReader?
    private var tiles = [(page: PDFPage, rect: CGRect)]()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func install(on reader: PaperReader) -> ReadingCover? {
        guard reader.window != nil, !reader.bounds.isEmpty, let document = reader.document,
              let clip = reader.documentView?.enclosingScrollView?.contentView else { return nil }
        let cover = ReadingCover(frame: reader.bounds)
        cover.reader = reader
        cover.clipsToBounds = true
        cover.wantsLayer = true
        reader.addSubview(cover, positioned: .above, relativeTo: nil)
        guard let start = reader.page(for: CGPoint(x: reader.bounds.midX, y: reader.bounds.minY), nearest: true),
              let end = reader.page(for: CGPoint(x: reader.bounds.midX, y: reader.bounds.maxY), nearest: true) else {
            cover.removeFromSuperview()
            return nil
        }
        let a = document.index(for: start), b = document.index(for: end)
        guard a != NSNotFound, b != NSNotFound else { cover.removeFromSuperview(); return nil }
        for index in min(a, b)...max(a, b) {
            guard let page = document.page(at: index) else { continue }
            let area = reader.convert(page.bounds(for: reader.displayBox), from: page)
            let placement = cover.convert(area, from: reader)
            if placement.intersects(cover.bounds) { cover.tiles.append((page, placement)) }
        }
        guard !cover.tiles.isEmpty else { cover.removeFromSuperview(); return nil }
        cover.needsDisplay = true
        clip.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(cover, selector: #selector(finish), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(cover, selector: #selector(finish), name: .PDFViewScaleChanged, object: reader)
        // A bounded lifetime also handles occluded windows that never get a draw callback.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak cover] in cover?.finish() }
        return cover
    }

    @objc func finish() {
        guard superview != nil else { return }
        NotificationCenter.default.removeObserver(self)
        removeFromSuperview()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let reader, let context = NSGraphicsContext.current?.cgContext else { return }
        for (sheet, rect) in tiles where rect.intersects(dirtyRect) {
            context.saveGState()
            context.clip(to: rect)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(rect)
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: reader.scaleFactor, y: reader.scaleFactor)
            sheet.draw(with: reader.displayBox, to: context)
            context.restoreGState()
        }
    }
}

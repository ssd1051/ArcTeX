import AppKit
import PDFKit

/// A view in the scrollable PDF document's own coordinate system. No
/// annotations, auxiliary windows, title bars, shadows, or changes to PDF data.
@MainActor final class InlinePage: NSView {
    let proof: LocalPreview
    private weak var viewer: PaperReader?
    private var scale: CGFloat = 1
    private var origin = CGPoint.zero

    static func fits(_ size: CGSize, layout: InlineLayout) -> Bool {
        let ink = size.height - 6
        return size.width.isFinite && size.height.isFinite && ink > 0 &&
            abs(size.width - 6 - layout.rect.width) < 0.7 &&
            ink <= layout.rect.height + 0.75 && ink >= layout.inkRect.height * 0.48
    }

    init(_ proof: LocalPreview, reader: PaperReader) {
        self.proof = proof
        viewer = reader
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(alignToPage), name: .PDFViewScaleChanged, object: reader)
        if let documentView = reader.documentView {
            documentView.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(alignToPage), name: NSView.frameDidChangeNotification,
                               object: documentView)
        }
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    @objc func alignToPage() {
        let layout = proof.layout
        guard let viewer, viewer.document === proof.original, let content = viewer.documentView,
              let page = viewer.document?.page(at: layout.page), page.rotation == 0 else {
            removeFromSuperview()
            return
        }
        let box = page.bounds(for: .mediaBox)
        let target = CGRect(x: box.minX + layout.rect.minX, y: box.maxY - layout.rect.maxY,
                            width: layout.rect.width, height: layout.rect.height)
        guard box.contains(target), layout.rect.width > 0 else { isHidden = true; return }
        let mapped = content.convert(viewer.convert(target, from: page), from: viewer)
        guard mapped.width.isFinite, mapped.height.isFinite, mapped.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = mapped
        isHidden = false
        scale = mapped.width / layout.rect.width
        let pad = min(layout.inkRect.minY - layout.rect.minY, max(0, layout.rect.height - (proof.size.height - 6)))
        origin = CGPoint(x: -3 * scale, y: mapped.height - (proof.size.height - 3 + pad) * scale)
        needsDisplay = true
        CATransaction.commit()
    }

    func localWord(at p: CGPoint) -> String? {
        guard bounds.contains(p), scale > 0 else { return nil }
        let point = CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale)
        return proof.document.page(at: 0)?.selectionForWord(at: point)?.string
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let page = proof.document.page(at: 0), let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
    }
}

extension PaperReader {
    func presentInline(_ proof: LocalPreview?) {
        guard inlinePage?.proof.id != proof?.id else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        inlinePage?.removeFromSuperview()
        inlinePage = nil
        guard let proof, proof.original === document, let content = documentView else { return }
        let view = InlinePage(proof, reader: self)
        inlinePage = view
        content.addSubview(view, positioned: .above, relativeTo: nil)
        view.alignToPage()
    }
}

import SwiftUI
import AppKit

struct CropSurface: NSViewRepresentable {
    let image: CGImage
    @Binding var selection: SlideCrop

    func makeNSView(context: Context) -> CropCanvas { CropCanvas(frame: .zero) }
    func updateNSView(_ view: CropCanvas, context: Context) {
        view.update(image, selection: selection) { selection = $0 }
    }
}

@MainActor
final class CropCanvas: NSView {
    private var bitmap: CGImage?
    private var slide: NSImage?
    private var onChange: ((SlideCrop) -> Void)?
    private var gesture: CropDrag?
    private(set) var selection = SlideCrop.full
    override var isFlipped: Bool { true }

    var layoutInfo: CropLayout {
        guard let size = slide?.size, bounds.width > 36, bounds.height > 36 else {
            return CropLayout(page: .zero, crop: selection)
        }
        let scale = min((bounds.width - 36) / size.width, (bounds.height - 36) / size.height)
        let w = size.width * scale
        let h = size.height * scale
        let page = CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        return CropLayout(page: page, crop: selection)
    }

    func update(_ image: CGImage, selection next: SlideCrop, onChange: @escaping (SlideCrop) -> Void) {
        self.onChange = onChange
        setAccessibilityLabel(L("Slide crop area", "幻灯片裁切区域"))
        if image !== bitmap {
            bitmap = image
            slide = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            gesture = nil
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            needsDisplay = true
        }
        if gesture == nil && next != selection {
            selection = next
            needsDisplay = true
        }
        if needsDisplay { window?.invalidateCursorRects(for: self) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let layout = layoutInfo
        guard !layout.page.isEmpty, let slide else { return }
        slide.draw(in: layout.page, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high.rawValue])
        let overlay = NSBezierPath(rect: layout.page)
        overlay.appendRect(layout.box)
        overlay.windingRule = .evenOdd
        NSColor(srgbRed: 0.06, green: 0.09, blue: 0.17, alpha: 0.50).setFill()
        overlay.fill()
        let blue = NSColor(srgbRed: 0.31, green: 0.31, blue: 0.87, alpha: 1)
        let outline = NSBezierPath(rect: layout.box)
        outline.lineWidth = 3
        NSColor.white.withAlphaComponent(0.8).setStroke()
        outline.stroke()
        blue.setStroke()
        outline.lineWidth = 1.6
        outline.stroke()
        for handle in CropHandle.edges {
            let p = handle.anchor(in: layout.box)
            let dot = NSBezierPath(roundedRect: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8),
                                   xRadius: 2, yRadius: 2)
            NSColor.white.setFill()
            dot.fill()
            dot.lineWidth = 1.6
            dot.stroke()
        }
    }

    override func resetCursorRects() {
        let layout = layoutInfo
        guard !layout.page.isEmpty else { return }
        addCursorRect(layout.page, cursor: .crosshair)
        addCursorRect(layout.zone(.move), cursor: .openHand)
        for edge in CropHandle.edges {
            addCursorRect(layout.zone(edge), cursor: edge.cursor)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let start = convert(event.locationInWindow, from: nil)
        gesture = CropDrag(layout: layoutInfo, start: start)
        if window?.isKeyWindow == true { gesture?.handle.cursor.set() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let gesture else { return }
        let next = gesture.result(at: convert(event.locationInWindow, from: nil))
        if window?.isKeyWindow == true { gesture.handle.cursor.set() }
        guard selection != next else { return }
        selection = next
        needsDisplay = true
        onChange?(next)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        gesture = nil
        window?.invalidateCursorRects(for: self)
    }
}

private extension CropHandle {
    @MainActor var cursor: NSCursor {
        switch self {
        case .move: return .closedHand
        case .draw: return .crosshair
        case .top, .bottom: return .resizeUpDown
        case .left, .right: return .resizeLeftRight
        default:
            guard #available(macOS 15, *) else { return .crosshair }
            let position: NSCursor.FrameResizePosition = north
                ? (west ? .topLeft : .topRight) : (west ? .bottomLeft : .bottomRight)
            return .frameResize(position: position, directions: .all)
        }
    }
}

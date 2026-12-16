import AppKit
import PDFKit

enum ZoomArea { case source, preview }

enum ZoomCommand {
    case larger, smaller, reset

    init?(key: String, flags: NSEvent.ModifierFlags) {
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        let shiftedPlus = modifiers == [.command, .shift] && (key == "+" || key == "=")
        guard modifiers == .command || shiftedPlus else { return nil }
        switch key {
        case "+", "=": self = .larger
        case "-", "−": self = .smaller
        case "0": self = .reset
        default: return nil
        }
    }
}

extension Studio {
    func preferZoom(_ area: ZoomArea) {
        (editor.textView?.window as? ZoomWorkspaceWindow)?.prefer(area)
    }

    func zoomSource(_ command: ZoomCommand) {
        switch command {
        case .larger: adjustSourceSize(font + 1)
        case .smaller: adjustSourceSize(font - 1)
        case .reset: adjustSourceSize(14)
        }
    }

    fileprivate func adjustSourceSize(_ next: CGFloat) {
        guard next.isFinite, editor.textView?.hasMarkedText() != true else { return }
        preferZoom(.source)
        let size = min(24, max(10, next))
        if size != font { font = size }
    }
}

/// Local to the paper window. PDFKit and NSTextView each have their own
/// scrolling descendants; route a command-scroll before those consume it.
@MainActor
final class ZoomWorkspaceWindow: NSWindow {
    weak var studio: Studio?
    private var lastArea: ZoomArea = .source
    private var accumulated: CGFloat = 0

    private var available: Bool {
        guard let studio else { return false }
        return attachedSheet == nil && NSApp.modalWindow == nil && !studio.showAISettings &&
            !studio.showCloud && studio.deckRequest == nil
    }

    private var source: NSScrollView? {
        guard let view = studio?.editor.textView?.enclosingScrollView,
              view.window === self, !view.isHiddenOrHasHiddenAncestor else { return nil }
        return view
    }

    private var preview: PDFView? {
        guard let studio, studio.showPDF, let view = studio.visiblePreview.pdfView,
              view.window === self, !view.isHiddenOrHasHiddenAncestor, view.document != nil else { return nil }
        return view
    }

    var keyboardArea: ZoomArea? {
        guard available, let studio else { return nil }
        // Includes the field editor used by SwiftUI file renaming, Find and AI prompts.
        if let text = firstResponder as? NSText, text !== studio.editor.textView { return nil }
        if firstResponder is NSTextField || studio.editor.textView?.hasMarkedText() == true { return nil }
        if preview != nil {
            if lastArea == .preview || source == nil { return .preview }
        }
        return source != nil ? .source : nil
    }

    func prefer(_ area: ZoomArea) {
        if area != lastArea { accumulated = 0 }
        lastArea = area
    }

    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let old = firstResponder
        let accepted = super.makeFirstResponder(responder)
        if accepted, old !== firstResponder, let view = firstResponder as? NSView, let area = area(for: view) {
            prefer(area)
        }
        return accepted
    }

    private func area(for view: NSView) -> ZoomArea? {
        if let preview, view === preview || view.isDescendant(of: preview) { return .preview }
        if let source, view === source || view.isDescendant(of: source) { return .source }
        return nil
    }

    private func hitArea(_ point: CGPoint) -> ZoomArea? {
        guard let host = contentView else { return nil }
        let hitPoint = host.superview?.convert(point, from: nil) ?? point
        guard let hit = host.hitTest(hitPoint) else { return nil }
        return area(for: hit)
    }

    func noteZoomClick(at point: CGPoint) {
        if available, let area = hitArea(point) { prefer(area) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.window === self {
            switch event.type {
            case .leftMouseDown: noteZoomClick(at: event.locationInWindow)
            case .scrollWheel:
                if event.phase.contains(.began) || !event.modifierFlags.contains(.command) { accumulated = 0 }
                if routeZoomWheel(at: event.locationInWindow, delta: event.scrollingDeltaY,
                    precise: event.hasPreciseScrollingDeltas, flags: event.modifierFlags,
                    momentum: !event.momentumPhase.isEmpty) { return }
            case .keyDown:
                if routeZoomKey(event) { return }
                if !event.modifierFlags.contains(.command), let editor = studio?.editor.textView,
                   firstResponder === editor { prefer(.source) }
            default: break
            }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        routeZoomKey(event) || super.performKeyEquivalent(with: event)
    }

    func routeZoomKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.window === self,
              let command = ZoomCommand(key: event.charactersIgnoringModifiers ?? "", flags: event.modifierFlags)
        else { return false }
        return zoom(command)
    }

    @discardableResult
    func zoom(_ command: ZoomCommand) -> Bool {
        guard let studio, let target = keyboardArea else { return false }
        accumulated = 0
        prefer(target)
        switch target {
        case .source: studio.zoomSource(command)
        case .preview:
            switch command {
            case .larger: studio.visiblePreview.zoom(1.15)
            case .smaller: studio.visiblePreview.zoom(1 / 1.15)
            case .reset: studio.visiblePreview.fit()
            }
        }
        return true
    }

    func routeZoomWheel(at point: CGPoint, delta: CGFloat, precise: Bool,
                        flags: NSEvent.ModifierFlags, momentum: Bool = false) -> Bool {
        guard flags.intersection([.command, .control, .option, .shift]) == .command,
              delta.isFinite, delta != 0, available, let studio, let target = hitArea(point) else { return false }
        guard !momentum else { return true }
        prefer(target)
        switch target {
        case .source:
            guard studio.editor.textView?.hasMarkedText() == false else { return false }
            // Batch tiny trackpad deltas into half-point changes to avoid
            // reflowing an entire manuscript for every fractional pixel.
            if accumulated * delta < 0 { accumulated = 0 }
            accumulated += precise ? min(2, max(-2, delta / 16)) : (delta > 0 ? 1 : -1)
            let change = (accumulated * 2).rounded(.towardZero) / 2
            if change != 0 {
                accumulated -= change
                studio.adjustSourceSize(studio.font + change)
            }
        case .preview:
            guard let reader = preview else { return false }
            let factor: CGFloat = precise ? exp(min(0.20, max(-0.20, delta / 175))) : (delta > 0 ? 1.15 : 1 / 1.15)
            studio.visiblePreview.zoom(factor, at: reader.convert(point, from: nil))
        }
        return true
    }
}

@MainActor
struct SourceZoomAnchor {
    private let character: Int
    private let distance: CGFloat

    init?(_ editor: EditorTextView) {
        let visible = editor.visibleRect
        guard !visible.isEmpty, visible.minY > 0 else { return nil }
        let point = CGPoint(x: editor.textContainerOrigin.x + 1, y: visible.minY + 3)
        let index = editor.characterIndexForInsertion(at: point)
        guard let row = editor.fragment(at: index), !row.isEmpty else { return nil }
        character = index
        distance = row.minY - visible.minY
    }

    func restore(_ editor: EditorTextView) {
        guard let scroll = editor.enclosingScrollView else { return }
        scroll.layoutSubtreeIfNeeded()
        guard let row = editor.fragment(at: character) else { return }
        let clip = scroll.contentView
        let proposed = clip.bounds.offsetBy(dx: 0, dy: row.minY - editor.visibleRect.minY - distance)
        guard proposed.minY.isFinite else { return }
        // NSTextView can still have its pre-zoom height during incremental
        // layout. Lay out the destination viewport before NSClipView clamps it.
        if let manager = editor.layoutManager, let container = editor.textContainer {
            let rect = proposed.offsetBy(dx: -editor.textContainerOrigin.x,dy: -editor.textContainerOrigin.y)
            manager.ensureLayout(forBoundingRect:rect.insetBy(dx:0,dy:-60),in:container)
        }
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
        editor.refreshCursor()
    }
}

@MainActor
extension PaperReader {
    /// Keep the original page point under the pointer, without text search or
    /// a PDFDestination jump. At the edges PDFKit clamps to its document bounds.
    func preservingZoomAnchor(_ point: CGPoint?, change: () -> Void) {
        let anchor = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
        guard anchor.x.isFinite, anchor.y.isFinite, let page = page(for: anchor, nearest: true) else {
            change()
            return
        }
        let mark = convert(anchor, to: page)
        change()
        layoutDocumentView()
        layoutSubtreeIfNeeded()
        guard let scroll = documentView?.enclosingScrollView else { return }
        let clip = scroll.contentView
        let current = clip.convert(convert(mark, from: page), from: self)
        let wanted = clip.convert(anchor, from: self)
        let next = clip.bounds.offsetBy(dx: current.x - wanted.x, dy: current.y - wanted.y)
        guard next.minX.isFinite, next.minY.isFinite else { return }
        clip.scroll(to: clip.constrainBoundsRect(next).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

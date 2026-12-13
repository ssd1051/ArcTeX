import AppKit
import PDFKit

extension PaperReader {
    func handleNavigationClick(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 2,
              event.modifierFlags.intersection([.control, .command, .shift, .option]).isEmpty,
              let window, event.window === window, let parent = window.contentView,
              let jump = bridge?.onDoubleClick, let document else { return false }
        let location = event.locationInWindow
        let point = convert(location, from: nil)
        // hitTest expects the receiver's *superview* coordinates. A SwiftUI
        // hosting view is flipped and can occupy only part of the window.
        let hitPoint = parent.superview?.convert(location, from: nil) ?? location
        guard visibleRect.contains(point), let sheet = page(for: point, nearest: false),
              let hit = parent.hitTest(hitPoint),
              hit === self || hit.isDescendant(of: self) else { return false }
        let pageIndex = document.index(for: sheet)
        guard pageIndex != NSNotFound else { return false }
        let local = convert(point, to: sheet)
        let media = sheet.bounds(for: .mediaBox)
        let changedWord = inlinePage.flatMap { $0.localWord(at: $0.convert(location, from: nil)) }
        let word = changedWord ?? sheet.selectionForWord(at: local)?.string ?? ""
        let topLeft = CGPoint(x: local.x - media.minX, y: media.maxY - local.y)
        jump(pageIndex, topLeft, word.trimmingCharacters(in: .whitespacesAndNewlines))
        return true
    }

    func showSourceLocation(page index: Int, rect: CGRect, word: String) {
        guard let document, index >= 0, index < document.pageCount, let sheet = document.page(at: index),
              rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite else { return }
        let media = sheet.bounds(for: .mediaBox)
        let pageRect = CGRect(x: media.minX + rect.minX, y: media.maxY - rect.maxY,
                              width: max(2, rect.width), height: max(2, rect.height))
        let target = pageRect.intersection(sheet.bounds(for: displayBox))
        guard !target.isNull, !target.isEmpty else { return }
        dismissSpotlight()
        let selection = sheet.closestWord(word, near: target) ?? sheet.selection(for: target).flatMap {
            guard !$0.bounds(for: sheet).intersection(target).isEmpty,
                  $0.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return nil }
            return $0
        }
        let destination = selection?.bounds(for: sheet) ?? target
        go(to: destination.insetBy(dx: -12, dy: -18), on: sheet)
        synchronize()
        if let selection {
            selection.color = NSColor.systemYellow.withAlphaComponent(0.56)
            highlightedSelections = [selection]
        } else {
            showBox(target, on: sheet)
        }
        clearHighlight = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            self?.dismissSpotlight()
        }
    }

    func dismissSpotlight() {
        clearHighlight?.cancel()
        clearHighlight = nil
        if highlightedSelections?.isEmpty == false { highlightedSelections = nil }
        spotlight?.removeFromSuperview()
        spotlight = nil
    }

    private func showBox(_ target: CGRect, on page: PDFPage) {
        guard let content = documentView else { return }
        let rect = content.convert(convert(target, from: page), from: self)
        let marker = SourceMarker(frame: rect.insetBy(dx: -3, dy: -3))
        content.addSubview(marker)
        spotlight = marker
    }
}

private final class SourceMarker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
        NSColor.systemYellow.withAlphaComponent(0.25).setFill()
        shape.fill()
        NSColor.systemOrange.withAlphaComponent(0.8).setStroke()
        shape.stroke()
    }
}

private extension PDFPage {
    func closestWord(_ word: String, near rect: CGRect) -> PDFSelection? {
        let token = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf16.count < 128, let text = string as NSString? else { return nil }
        var offset = 0
        var best: (score: CGFloat, match: PDFSelection)?
        // Search only this page. Reject matches on a different line or in
        // a distant column when a common word appears more than once.
        while offset < text.length {
            let remaining = NSRange(location: offset, length: text.length - offset)
            let range = text.range(of: token, options: [.caseInsensitive], range: remaining)
            guard range.location != NSNotFound, range.length > 0 else { break }
            offset = NSMaxRange(range)
            guard let match = selection(for: range) else { continue }
            let area = match.bounds(for: self)
            guard area.intersects(rect.insetBy(dx: -36, dy: -18)) else { continue }
            let score = 5 * abs(area.midY - rect.midY) + abs(area.midX - rect.midX)
            if score < (best?.score ?? .infinity) { best = (score, match) }
        }
        return best?.match
    }
}

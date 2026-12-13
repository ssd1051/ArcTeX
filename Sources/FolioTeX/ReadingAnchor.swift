import AppKit
import PDFKit

/// The same line can move after a reflow. Anchor it to an actual view-space
/// coordinate, falling back to the same PDF point for diagrams or deleted text.
@MainActor
struct ReadingAnchor {
    private let page: Int
    private let count: Int
    private let screen: CGPoint
    private let point: CGPoint
    private let text: String?
    private let scale: CGFloat
    private let fitting: Bool

    init?(_ reader: PaperReader) {
        let middle = CGPoint(x: reader.bounds.midX, y: reader.bounds.midY)
        guard let document = reader.document, !reader.bounds.isEmpty,
              let sheet = reader.page(for: middle, nearest: true) ?? reader.currentPage else { return nil }
        let index = document.index(for: sheet)
        guard index != NSNotFound else { return nil }
        page = index
        count = document.pageCount
        scale = reader.scaleFactor
        fitting = reader.autoScales
        let area = reader.convert(reader.bounds, to: sheet).intersection(sheet.bounds(for: reader.displayBox))
        let mark = ReadingAnchor.marker(on: sheet, within: area)
        point = mark?.point ?? reader.convert(middle, to: sheet)
        text = mark?.text
        screen = reader.convert(point, from: sheet)
    }

    func restore(_ reader: PaperReader, in document: PDFDocument) {
        if fitting { reader.autoScales = true }
        else if scale.isFinite && scale > 0 {
            reader.autoScales = false
            reader.scaleFactor = scale
        }
        guard document.pageCount > 0, let (target, position) = resolve(in: document) else { return }
        reader.layoutDocumentView()
        // Keep PDFKit's page selection in sync with direct clip-view scrolling.
        reader.go(to: PDFDestination(page: target, at: position))
        reader.layoutSubtreeIfNeeded()
        guard let scroll = reader.documentView?.enclosingScrollView else {
            reader.go(to: PDFDestination(page: target, at: position))
            return
        }
        let clip = scroll.contentView
        let current = clip.convert(reader.convert(position, from: target), from: reader)
        let desired = clip.convert(screen, from: reader)
        let next = clip.bounds.offsetBy(dx: current.x - desired.x, dy: current.y - desired.y)
        guard next.origin.x.isFinite, next.origin.y.isFinite else { return }
        clip.scroll(to: clip.constrainBoundsRect(next).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func resolve(in document: PDFDocument) -> (PDFPage, CGPoint)? {
        let base = min(page, document.pageCount - 1)
        guard let original = document.page(at: base) else { return nil }
        guard let text else { return (original, point) }
        // Search locally, including the expected position after adding/removing
        // front matter. Do not block typing by searching an entire book.
        let delta = document.pageCount - count
        var visited = Set<Int>()
        for shift in [0, delta, -1, 1, -2, 2, -3, 3] {
            let index = page + shift
            guard index >= 0, index < document.pageCount, visited.insert(index).inserted,
                  let sheet = document.page(at: index), let content = sheet.string as NSString? else { continue }
            let found = content.range(of: text, options: .literal)
            guard found.location != NSNotFound,
                  let selected = sheet.selection(for: found) else { continue }
            let box = selected.bounds(for: sheet)
            guard !box.isNull, !box.isEmpty else { continue }
            // Keep horizontal panning unchanged unless the text moved to a
            // different column. Minor word spacing changes should not jiggle it.
            let x = abs(point.x - box.midX) > 50 ? box.midX : point.x
            return (sheet, CGPoint(x: x, y: box.midY))
        }
        return (original, point)
    }

    private static func marker(on sheet: PDFPage, within rect: CGRect) -> (text: String, point: CGPoint)? {
        guard !rect.isEmpty, let content = sheet.string as NSString?, content.length > 8 else { return nil }
        for row in [0.5, 0.45, 0.55, 0.33, 0.67, 0.2, 0.8] {
            for col in [0.5, 0.28, 0.72] {
                let p = CGPoint(x: rect.minX + CGFloat(col) * rect.width, y: rect.minY + CGFloat(row) * rect.height)
                guard let line = sheet.selectionForLine(at: p),
                      let full = line.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                      full.count >= 9 else { continue }
                let phrase = String(full.prefix(64))
                let range = content.range(of: phrase, options: .literal)
                guard range.location != NSNotFound, range == content.range(of: phrase, options: [.literal, .backwards]),
                      let selection = sheet.selection(for: range) else { continue }
                let box = selection.bounds(for: sheet)
                guard box.intersects(rect), box.height > 1, box.height < 52 else { continue }
                return (phrase, CGPoint(x: box.midX, y: box.midY))
            }
        }
        return nil
    }
}

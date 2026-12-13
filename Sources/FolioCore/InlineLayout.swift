import CoreGraphics
import Foundation

/// Geometry in unscaled PDF points, measured from the media box's upper left.
/// Use the original column width for typesetting. The whiteout must be clipped
/// to rect, even when the new fragment requires another line or column.
struct InlineLayout: Equatable, Sendable {
    let page: Int
    let rect: CGRect
    let fontSize: Double
    let indent: Bool
    let lineHeight: CGFloat
    let inkRect: CGRect

    static func locate(index: SyncIndex, file: URL, block: Excerpt,
                       pageWidths: [CGFloat], acm: Bool) -> InlineLayout? {
        guard block.first > 0, block.first <= block.line, block.line <= block.last,
              !block.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let path = file.standardizedFileURL.path
        let lines = block.first...block.last
        func belongs(_ spot: SyncSpot) -> Bool {
            lines.contains(spot.line) && spot.file.path == path
        }
        let hits = index.spots.filter { spot in
            guard belongs(spot), pageWidths.indices.contains(spot.page) else { return false }
            return usable(spot.rect, width: pageWidths[spot.page], acm: acm)
        }
        guard let page = hits.first?.page, hits.allSatisfy({ $0.page == page }) else { return nil }
        let width = pageWidths[page]
        let boxes = index.spots.filter { $0.page == page && usable($0.rect, width: width, acm: acm) }
        let selected = rows(hits.map(\.rect))
        guard let ink = selected.first.map({ start in selected.dropFirst().reduce(start) { $0.union($1) } }),
              ink.width >= 3, ink.height >= 3 else { return nil }

        let display = isEquation(block.content)
        let pageRows = rows(boxes.map(\.rect))
        guard let column = columnBounds(ink, selected, pageRows, width, acm, display) else { return nil }
        let leading = spacing(selected, pageRows, column, acm)
        guard continuous(selected, leading: leading, display: display) else { return nil }
        let foreign = boxes.filter { !belongs($0) }.map(\.rect)
        guard let safe = coverage(column, ink, leading, foreign) else { return nil }

        let pointSize = acm ? 8.97 : max(7, min(15, (leading / 1.2).rounded() * 72 / 72.27))
        let firstOffset = (selected.first?.minX ?? column.minX) - column.minX
        let indent = !display && !block.content.hasPrefix(#"\noindent"#)
            && firstOffset > pointSize * 0.5 && firstOffset < pointSize * 2.5
        return InlineLayout(page: page, rect: safe, fontSize: pointSize, indent: indent,
                            lineHeight: leading, inkRect: ink)
    }

    private static func usable(_ box: CGRect, width: CGFloat, acm: Bool) -> Bool {
        guard width.isFinite, (72...14_400).contains(width), box.minX.isFinite, box.minY.isFinite,
              box.width > 0.4, (3.9...60).contains(box.height), box.minX >= 0,
              box.maxX <= width + 1, box.minY >= 0, box.maxY < 14_400 else { return false }
        // acmart review repeats the final source tag for running heads, folios,
        // and every line number. These are outside the two text columns.
        if acm && (box.minY < width * 0.115 || box.width > width * 0.51) { return false }
        if box.height < 7 && box.minY > width * 1.08 && box.width >= width * 0.35 { return false }
        return true
    }

    private static func isEquation(_ text: String) -> Bool {
        text.hasPrefix(#"\["#) || text.hasPrefix(#"\begin{"#) || text.hasPrefix("$$")
    }

    /// SyncTeX divides a physical line at source-line transitions. Merge
    /// adjacent pieces but never bridge a gutter just because y is identical.
    private static func rows(_ boxes: [CGRect]) -> [CGRect] {
        let ordered = boxes.sorted { $0.midY < $1.midY }
        var rows: [CGRect] = []
        var start = 0
        while start < ordered.count {
            var end = start + 1
            while end < ordered.count && ordered[end].midY - ordered[start].midY < 2.5 { end += 1 }
            let group = ordered[start..<end].sorted { $0.minX < $1.minX }
            var merged = group[0]
            for piece in group.dropFirst() {
                if piece.minX <= merged.maxX + 1.5 {
                    merged = merged.union(piece)
                } else {
                    rows.append(merged)
                    merged = piece
                }
            }
            rows.append(merged)
            start = end
        }
        return rows
    }

    private static func columnBounds(_ ink: CGRect, _ selected: [CGRect], _ rows: [CGRect],
                                     _ width: CGFloat, _ acm: Bool, _ display: Bool) -> CGRect? {
        let middle = width / 2
        let spansCenter = selected.contains { $0.minX < middle - 12 && $0.maxX > middle + 12 }
        let left = selected.contains { $0.maxX <= middle }
        let right = selected.contains { $0.minX >= middle }
        if left && right && !spansCenter { return nil }
        let dual = !spansCenter && (acm || ink.minX < width * 0.16 || ink.minX >= middle
            || rows.contains { line in
                guard line.width > width * 0.27 else { return false }
                if line.minX > middle { return true }
                return line.minX < width * 0.18 && line.maxX <= middle && middle - line.maxX < width * 0.06
            })
        guard !(dual && ink.minX < middle && ink.maxX > middle) else { return nil }
        let inRight = ink.midX >= middle
        let candidates = rows.filter {
            guard $0.width >= width * 0.25, $0.height <= 16 else { return false }
            if dual { return inRight ? $0.minX >= middle : $0.maxX <= middle }
            return $0.minX < middle && $0.maxX > middle && $0.width < width * 0.91
        }
        let nearby = candidates.filter { abs($0.midY - ink.midY) <= max(180, ink.height) }
        let lines = nearby.isEmpty ? candidates : nearby
        var column = lines.max(by: { $0.width < $1.width }) ?? ink
        if !dual && column.width < width * 0.38 && ink.minX < middle && !display {
            column = CGRect(x: ink.minX, y: ink.minY, width: width - 2 * ink.minX, height: ink.height)
        }
        guard column.width >= 48, column.minX <= ink.minX + 2,
              column.maxX >= ink.maxX - 2 else { return nil }
        if dual && column.width > width * 0.49 { return nil }
        if display && lines.isEmpty && column.width < width * 0.29 { return nil }
        return column.union(ink)
    }

    private static func spacing(_ selected: [CGRect], _ all: [CGRect],
                                _ column: CGRect, _ acm: Bool) -> CGFloat {
        func step(_ boxes: [CGRect]) -> CGFloat? {
            let values = zip(boxes, boxes.dropFirst()).map { $1.midY - $0.midY }
                .filter { (8...19).contains($0) }.sorted()
            return values.isEmpty ? nil : values[values.count / 2]
        }
        if let size = step(selected) { return size }
        let same = all.filter { $0.midX >= column.minX && $0.midX <= column.maxX &&
            abs($0.midY - column.midY) < 160 && $0.width > column.width * 0.35 }
        return step(same) ?? (acm ? 10.96 : 11.96)
    }

    private static func continuous(_ rows: [CGRect], leading: CGFloat, display: Bool) -> Bool {
        let limit = leading * (display ? 3.2 : 1.8)
        return zip(rows, rows.dropFirst()).allSatisfy { $1.minY - $0.maxY < limit }
    }

    private static func coverage(_ column: CGRect, _ ink: CGRect, _ leading: CGFloat,
                                 _ foreign: [CGRect]) -> CGRect? {
        let pad = min(1.5, leading * 0.12)
        var top = max(0, ink.minY - pad)
        var bottom = ink.maxY + pad
        for box in foreign {
            guard box.maxX > column.minX + 0.5, box.minX < column.maxX - 0.5,
                  box.maxY > top, box.minY < bottom else { continue }
            if box.maxY <= ink.minY + 0.2 { top = max(top, box.maxY) }
            else if box.minY >= ink.maxY - 0.2 { bottom = min(bottom, box.minY) }
            else { return nil }
        }
        return CGRect(x: column.minX, y: top, width: column.width, height: bottom - top)
    }
}

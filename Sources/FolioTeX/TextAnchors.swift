import Foundation
import PDFKit

/// Macro-expanded text such as an ACM abstract can be attributed to
/// \maketitle. Use the surrounding words to disambiguate those cases.
extension Studio {
    func matchPDF(word: String, text: String, line: Int, hint: SyncSpot?) -> SyncSpot? {
        let term = AnchorMatch.token(word)
        guard let pdf, !term.isEmpty, term.utf16.count <= 96 else { return nil }
        let actual = editor.textView?.selectedRange() ?? selection
        let source = text as NSString
        let selectedWord = actual.location >= 0 && actual.length > 0 && actual.length <= 110 &&
            actual.location <= source.length - actual.length && Range(actual, in: text) != nil &&
            source.substring(with: actual).caseInsensitiveCompare(term) == .orderedSame
        let target = selectedWord ? actual : Self.sourceSelection(text: text, line: line, word: term)
        guard target.location != NSNotFound, target.length > 0, target.length <= 110 else { return nil }
        let context = AnchorMatch.context(source, target)
        var best: (Double, SyncSpot)?
        let pages = (0..<min(160, pdf.pageCount)).sorted {
            abs($0 - (hint?.page ?? 0)) < abs($1 - (hint?.page ?? 0))
        }
        for pageIndex in pages {
            guard let page = pdf.page(at: pageIndex), let source = page.string as NSString? else { continue }
            let media = page.bounds(for: .mediaBox)
            for range in AnchorMatch.matches(term, in: source) {
                let score = AnchorMatch.similarity(context, AnchorMatch.context(source, range))
                guard score >= (best?.0 ?? 0) - 3, let match = page.selection(for: range) else { continue }
                let rect = match.bounds(for: page)
                guard !rect.isNull, rect.width > 0 else { continue }
                let top = CGRect(x: rect.minX - media.minX, y: media.maxY - rect.maxY,
                                 width: rect.width, height: rect.height)
                let close = hint.map { $0.page == pageIndex && $0.rect.insetBy(dx: -6, dy: -6).intersects(top) } == true
                let priority = score + (close ? 3 : 0)
                if priority > (best?.0 ?? -1) {
                    best = (priority, SyncSpot(file: file, line: line, page: pageIndex, rect: top))
                }
            }
            if (best?.0 ?? 0) >= 7 { break }
        }
        guard let best, best.0 > 1 || (hint == nil && term.count > 4) else { return nil }
        return best.1
    }

    func matchSource(word: String, page index: Int, point: CGPoint, hint: SyncSpot?) -> SyncSpot? {
        let term = AnchorMatch.token(word)
        guard !term.isEmpty, term.utf16.count <= 96, let page = pdf?.page(at: index),
              let contents = page.string as NSString? else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        let hit = CGPoint(x: point.x + bounds.minX, y: bounds.maxY - point.y)
        var bestRect = CGRect.null
        var nearest: NSRange?
        for range in AnchorMatch.matches(term, in: contents) {
            guard let sel = page.selection(for: range) else { continue }
            let box = sel.bounds(for: page)
            if box.insetBy(dx: -3, dy: -4).contains(hit) {
                nearest = range
                bestRect = box
                break
            }
        }
        guard let nearest, let inputs = syncIndex?.inputFiles else { return nil }
        let context = AnchorMatch.context(contents, nearest)
        let rect = CGRect(x: bestRect.minX - bounds.minX, y: bounds.maxY - bestRect.maxY,
                          width: bestRect.width, height: bestRect.height)
        var best: (Double, SyncSpot)?
        for url in inputs.prefix(128) where ["tex","ltx"].contains(url.pathExtension.lowercased()) {
            guard let content = url == file ? text : try? Workspace.read(url),
                  content.utf8.count < 1_048_576 else { continue }
            let lines = EditorLines(content)
            let source = content as NSString
            for range in AnchorMatch.matches(term, in: source) {
                let line = lines.index(at: range.location) + 1
                let raw = source.substring(with: source.lineRange(for: range)).trimmingCharacters(in: .whitespaces)
                if raw.hasPrefix("%") { continue }
                let close = hint.map { $0.file == url && abs(line - $0.line) < 3 } == true
                let score = AnchorMatch.similarity(context, AnchorMatch.context(source, range)) + (close ? 2 : 0)
                if score > (best?.0 ?? -1) {
                    best = (score, SyncSpot(file: url, line: line, page: index, rect: rect))
                }
            }
        }
        guard let best, best.0 > 1 || (hint == nil && term.count > 4) else { return nil }
        return best.1
    }
}

private enum AnchorMatch {
    static func token(_ raw: String) -> String {
        raw.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            .replacingOccurrences(of: "ﬁ", with: "fi").replacingOccurrences(of: "ﬂ", with: "fl")
    }

    static func matches(_ term: String, in source: NSString) -> [NSRange] {
        var matches = [NSRange]()
        var cursor = 0
        while cursor < source.length, matches.count < 128 {
            let range = source.range(of: term, options: [.caseInsensitive, .diacriticInsensitive],
                                     range: NSRange(location: cursor, length: source.length - cursor))
            if range.location == NSNotFound || range.length == 0 { break }
            cursor = NSMaxRange(range)
            matches.append(range)
        }
        return matches
    }

    static func context(_ text: NSString, _ range: NSRange) -> ([String], [String]) {
        let start = max(0, range.location - 64)
        let end = NSMaxRange(range)
        func tokens(_ s: String) -> [String] {
            s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let left = text.substring(with: NSRange(location: start, length: range.location - start))
        let right = text.substring(with: NSRange(location: end, length: min(64, text.length - end)))
        return (Array(tokens(left).reversed().prefix(5)), Array(tokens(right).prefix(5)))
    }

    static func similarity(_ lhs: ([String], [String]), _ rhs: ([String], [String])) -> Double {
        func same(_ a: [String], _ b: [String]) -> Int {
            zip(a, b).prefix { $0 == $1 }.count
        }
        return Double(same(lhs.0, rhs.0) + same(lhs.1, rhs.1))
    }
}

import Foundation

/// A local typesetting request never crosses a blank line, section boundary,
/// float or external input. Lines are one-based in the editor and in SyncTeX.
struct Excerpt: Sendable {
    let content: String
    let first: Int
    let last: Int
    let line: Int

    private static let excluded = try! NSRegularExpression(
        pattern: #"\\(?:documentclass|usepackage|includegraphics|input|include|import|write|openout|read|catcode|bibliography|bibliographystyle|newcommand|renewcommand|def|special|directlua|begin\s*\{(?:figure|table|document|tikzpicture|verbatim|tabular))\b"#)
    private static let boundary = try! NSRegularExpression(
        pattern: #"^\s*\\(?:part|chapter|(?:sub){0,2}section|begin|end|title|author|maketitle|includegraphics|input|include|caption|label|bibliography|item|paragraph|subparagraph|centering|\\|\[|\])(?:\b|$)"#)
    private static let mathStart = try! NSRegularExpression(
        pattern: #"\\begin\s*\{(alignat|align|gather|multline|equation|displaymath|flalign)(\*?)\}|\\\["#)

    static func change(from old: String, to current: String) -> Excerpt? {
        guard !current.isEmpty, current.utf8.count <= 1_048_576 else { return nil }
        let text = current.replacingOccurrences(of:"\r\n",with:"\n")
        let previous = old.replacingOccurrences(of:"\r\n",with:"\n")
        let rows = text.components(separatedBy: "\n")
        let prior = previous.components(separatedBy: "\n")
        let difference = zip(rows, prior).prefix { $0 == $1 }.count
        guard difference < rows.count else { return nil }
        let suffix = zip(rows.reversed(), prior.reversed()).prefix { $0 == $1 }.count
        let end = rows.count - suffix
        guard difference < end else { return nil }
        let touched = (difference..<end).filter { !rows[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        guard let focus = touched.first, let lastEdit = touched.last else { return nil }
        guard !rows[focus].trimmingCharacters(in: .whitespaces).hasPrefix("%") else { return nil }
        if let start = rows.firstIndex(where: { $0.contains(#"\begin{document}"#) }), focus <= start { return nil }
        let region = equation(in: rows, at: focus) ?? paragraph(in: rows, at: focus)
        guard region.contains(lastEdit) else { return nil }
        let block = rows[region].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !block.isEmpty, block.utf8.count < 12_288,
              !matches(excluded, block), !block.hasPrefix("%"),
              !block.hasPrefix(#"\end{"#), !block.hasPrefix(#"\label{"#) else { return nil }
        return Excerpt(content: block, first: region.lowerBound + 1, last: region.upperBound + 1, line: focus + 1)
    }

    private static func matches(_ re: NSRegularExpression, _ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    private static func equation(in rows: [String], at focus: Int) -> ClosedRange<Int>? {
        for index in stride(from: focus, through: max(0, focus - 48), by: -1) {
            let row = rows[index]
            if row.trimmingCharacters(in: .whitespaces).isEmpty { break }
            let source = row as NSString
            guard let match = mathStart.firstMatch(in: row, range: NSRange(location: 0, length: source.length)) else { continue }
            let open = source.substring(with: match.range)
            let close = open == #"\["# ? #"\]"# : open.replacingOccurrences(of: "begin", with: "end")
            let limit = min(rows.count - 1, index + 60)
            guard let last = (index...limit).first(where: { rows[$0].contains(close) }), last >= focus else { return nil }
            return index...last
        }
        return nil
    }

    private static func paragraph(in rows: [String], at focus: Int) -> ClosedRange<Int> {
        func stop(_ line: String) -> Bool {
            let text = line.trimmingCharacters(in: .whitespaces)
            return text.isEmpty || text.hasPrefix("%") || matches(boundary, line)
        }
        if stop(rows[focus]) { return focus...focus }
        var low = focus, high = focus
        while low > 0, low > focus - 40, !stop(rows[low - 1]) { low -= 1 }
        while high + 1 < rows.count, high < focus + 40, !stop(rows[high + 1]) { high += 1 }
        return low...high
    }
}

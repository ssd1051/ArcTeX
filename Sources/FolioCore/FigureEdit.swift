import Foundation

struct FigurePatch {
    let range: NSRange
    let replacement: String
    let isReplacement: Bool
}

enum FigureEdit {
    private struct InvalidEdit: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func isValid(_ selection: NSRange, in text: String) -> Bool {
        let length = text.utf16.count
        return selection.location >= 0 && selection.location <= length && selection.length >= 0
            && selection.length <= length - selection.location && Range(selection, in: text) != nil
    }

    static func imagePath(in text: String, selection: NSRange) -> String? {
        guard isValid(selection, in: text), text.contains(#"\includegraphics"#) else { return nil }
        let source = FigureSource(text)
        guard !source.isComment(selection.location), let command = source.image(at: selection) else { return nil }
        return source.original.substring(with: NSRange(command.argument))
    }

    static func referencedPaths(in text: String) -> [String] {
        images(in: text).map(\.path)
    }

    static func images(in text: String) -> [(path: String, range: NSRange)] {
        guard text.contains(#"\includegraphics"#) else { return [] }
        let source = FigureSource(text)
        return source.commands.compactMap { command in
            guard command.name == "includegraphics" else { return nil }
            let path = source.original.substring(with: NSRange(command.argument))
            return (path: path, range: NSRange(command.start..<command.end))
        }
    }

    static func plan(in text: String, selection: NSRange, path: String) throws -> FigurePatch {
        guard path.range(of: #"\A(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*\.pdf\z"#,
                         options: .regularExpression) != nil else {
            throw InvalidEdit(L(
                "Invalid figure path. Use a relative path to a PDF in this project.",
                "插图路径无效。请使用项目内的 PDF 相对路径。"
            ))
        }
        return try patch(in: text, selection: selection, path: path)
    }

    static func planNative(in text: String, selection: NSRange, path: String) throws -> FigurePatch {
        guard isNativePath(path) else {
            throw InvalidEdit(L(
                "Use a relative path to a PDF, PNG, or JPEG file in this project.",
                "请使用项目内的 PDF、PNG 或 JPEG 相对路径。"
            ))
        }
        return try patch(in: text, selection: selection, path: path)
    }

    static func isNativePath(_ path: String) -> Bool {
        guard ["pdf", "png", "jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased()),
              !path.contains("  ") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.hasPrefix(".") && !part.hasPrefix(" ") && !part.hasSuffix(" ") &&
                part.range(of: #"\A[\p{L}\p{M}\p{N}_(). -]+\z"#, options: .regularExpression) != nil
        }
    }

    private static func patch(in text: String, selection: NSRange, path: String) throws -> FigurePatch {
        guard isValid(selection, in: text) else {
            throw InvalidEdit(L("The selection changed. Choose the figure location again.", "选区已改变，请重新选择插图位置。"))
        }
        let source = FigureSource(text)
        guard !source.isComment(selection.location) else {
            throw InvalidEdit(L(
                "The cursor is inside a LaTeX comment. Move it to the document body or an existing figure.",
                "光标在 LaTeX 注释中，请将光标移到正文或已有插图处。"
            ))
        }
        if let match = source.image(at: selection) {
            return source.patch(for: match, path: path)
        }
        return FigurePatch(range: selection, replacement: #"\includegraphics[width=\linewidth]{\#(path)}"#,
                           isReplacement: selection.length != 0)
    }

    // Share the balanced-group parser so rename patches use the same UTF-16
    // coordinates as interactive figure edits.
    static func argument(_ input: [UInt16], at index: inout Int, optional: Bool) -> Range<Int>? {
        FigureSource.group(input, at: &index, optional: optional)
    }

    static func needsGraphics(_ text: String) -> Bool { !FigureSource(text).hasGraphics }

    static func addingGraphics(to text: String) throws -> String {
        let source = FigureSource(text)
        if source.hasGraphics { return text }
        guard let begin = source.documentStart else {
            throw InvalidEdit(L(
                "Could not find \\begin{document}. Set the correct main file or load graphicx manually.",
                "未找到 \\begin{document}，请先设置正确的主文件或手动引入 graphicx。"
            ))
        }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let original = text as NSString
        let lineStart = original.lineRange(for: NSRange(location: begin, length: 0)).location
        let before = original.substring(with: NSRange(location: lineStart, length: begin - lineStart))
        let inline = !before.trimmingCharacters(in: .whitespaces).isEmpty
        let addition = (inline ? newline : "") + #"\usepackage{graphicx}"# + newline
        return original.replacingCharacters(in: NSRange(location: inline ? begin : lineStart, length: 0),
                                            with: addition)
    }
}

private struct FigureCommand {
    let name: String
    let start: Int
    let options: Range<Int>?
    let argument: Range<Int>
    var end: Int { argument.upperBound + 1 }

    func contains(_ selection: NSRange) -> Bool {
        start <= selection.location && NSMaxRange(selection) <= end
    }
}

// NSTextView selections use UTF-16 offsets. Mask comments with equal-length spaces
// so all ranges refer to the original file, including non-BMP text and CRLF.
private struct FigureSource {
    let original: NSString
    let units: [UInt16]
    let comments: [Range<Int>]
    let commands: [FigureCommand]

    init(_ text: String) {
        original = text as NSString
        let buffer = Array(text.utf16)
        comments = Self.commentRanges(buffer)
        var masked = buffer
        for range in comments {
            masked.replaceSubrange(range, with: repeatElement(UInt16(32), count: range.count))
        }
        units = masked
        commands = Self.scan(masked)
    }

    private static func commentRanges(_ input: [UInt16]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var index = 0
        while index < input.count {
            switch input[index] {
            case 92: index += 2 // escaped percent or escaped backslash
            case 37:
                let start = index
                while index < input.count, input[index] != 10, input[index] != 13 { index += 1 }
                ranges.append(start..<index)
            default: index += 1
            }
        }
        return ranges
    }

    var documentStart: Int? {
        commands.first { $0.name == "begin" && value($0.argument) == "document" }?.start
    }

    func isComment(_ location: Int) -> Bool {
        comments.contains { location > $0.lowerBound && location <= $0.upperBound }
    }

    func image(at selection: NSRange) -> FigureCommand? {
        commands.last { $0.name == "includegraphics" && $0.contains(selection) }
    }

    var hasGraphics: Bool {
        let stop = documentStart ?? units.count
        return commands.contains { command in
            guard command.start < stop, ["usepackage", "RequirePackage"].contains(command.name) else { return false }
            return value(command.argument).split(separator: ",").contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines) == "graphicx"
            }
        }
    }

    private func value(_ range: Range<Int>) -> String {
        String(decoding: units[range], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func scan(_ input: [UInt16]) -> [FigureCommand] {
        var result: [FigureCommand] = []
        var index = 0
        while index < input.count {
            guard input[index] == 92 else { index += 1; continue }
            let start = index
            index += 1
            while index < input.count, (65...90).contains(input[index]) || (97...122).contains(input[index]) {
                index += 1
            }
            guard index > start + 1 else { index += 1; continue }
            let name = String(decoding: input[start+1..<index], as: UTF16.self)
            guard ["usepackage", "RequirePackage", "includegraphics", "begin"].contains(name) else { continue }
            if name == "includegraphics", index < input.count, input[index] == 42 { index += 1 }
            let options = group(input, at: &index, optional: true)
            guard let arg = group(input, at: &index, optional: false) else { continue }
            result.append(FigureCommand(name: name, start: start, options: options, argument: arg))
        }
        return result
    }

    fileprivate static func group(_ input: [UInt16], at index: inout Int, optional: Bool) -> Range<Int>? {
        while index < input.count, isSpace(input[index]) { index += 1 }
        guard index < input.count, input[index] == (optional ? 91 : 123) else { return nil }
        let start = index + 1
        var cursor = start
        var depth = 0
        while cursor < input.count {
            let unit = input[cursor]
            if unit == 92 { cursor += 2; continue }
            if depth == 0, unit == (optional ? 93 : 125) {
                index = cursor + 1
                return start..<cursor
            }
            if unit == 123 { depth += 1 }
            if unit == 125 { depth -= 1 }
            if depth < 0 { return nil }
            cursor += 1
        }
        return nil
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        unit == 32 || (9...13).contains(unit)
    }

    func patch(for command: FigureCommand, path: String) -> FigurePatch {
        let fields = command.options.map(optionFields) ?? []
        let pages = fields.compactMap(pageValue)
        if !pages.isEmpty, let options = command.options, !path.lowercased().hasSuffix(".pdf") {
            return rasterPatch(command, options: options, fields: fields, path: path)
        }
        guard let first = pages.first else {
            return FigurePatch(range: NSRange(command.argument), replacement: path, isReplacement: true)
        }
        // The exported PDF always contains one page. Keep all unrelated options intact.
        let start = first.lowerBound
        let span = start..<command.argument.upperBound
        let changed = (pages + [command.argument]).reversed().reduce(original.substring(with: NSRange(span))) { result, range in
            let relative = NSRange(location: range.lowerBound - start, length: range.count)
            return (result as NSString).replacingCharacters(in: relative, with: range == command.argument ? path : "1")
        }
        return FigurePatch(range: NSRange(span), replacement: changed, isReplacement: true)
    }

    private func rasterPatch(_ command: FigureCommand, options: Range<Int>, fields: [Range<Int>],
                             path: String) -> FigurePatch {
        let kept = fields.filter { pageValue($0) == nil && !value($0).isEmpty }
        let entries = kept.map { original.substring(with: NSRange($0)) }.joined(separator: ",")
        let brackets = entries.isEmpty ? "" : "[" + entries + "]"
        let between = original.substring(with: NSRange((options.upperBound + 1)..<command.argument.lowerBound))
        return FigurePatch(range: NSRange((options.lowerBound - 1)..<command.argument.upperBound),
                           replacement: brackets + between + path, isReplacement: true)
    }

    private func pageValue(_ field: Range<Int>) -> Range<Int>? {
        guard let equals = units[field].firstIndex(of: 61), value(field.lowerBound..<equals) == "page" else {
            return nil
        }
        var lower = equals + 1
        var upper = field.upperBound
        while lower < upper, Self.isSpace(units[lower]) { lower += 1 }
        while lower < upper, Self.isSpace(units[upper - 1]) { upper -= 1 }
        if lower + 1 < upper, units[lower] == 123, units[upper - 1] == 125 {
            lower += 1
            upper -= 1
        }
        return lower..<upper
    }

    private func optionFields(_ options: Range<Int>) -> [Range<Int>] {
        var start = options.lowerBound
        var result: [Range<Int>] = []
        var depth = 0
        var escaped = false
        for pos in options.lowerBound...options.upperBound {
            let unit = pos == options.upperBound ? 44 : units[pos]
            if escaped { escaped = false; continue }
            if unit == 92 { escaped = true; continue }
            if unit == 123 { depth += 1 }
            if unit == 125 { depth -= 1 }
            guard unit == 44, depth == 0 else { continue }
            result.append(start..<pos)
            start = pos + 1
        }
        return result
    }
}

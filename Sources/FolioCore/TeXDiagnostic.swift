import Foundation
import CryptoKit

struct TeXDiagnostic: Identifiable, Hashable, Sendable {
    enum Severity: String, Hashable, Sendable { case error, warning }
    let id: String
    let severity: Severity
    let file: URL?
    let line: Int?
    private let rawMessage: String
    private let guidance: TeXDiagnosticAdvice
    var message: String {
        rawMessage.isEmpty ? L("Compilation failed. See the full log for details.", "编译未成功完成，请查看完整日志。") : rawMessage
    }
    var title: String { guidance.title }
    var advice: String { guidance.advice }
    let excerpt: String?
    let replacement: String?
    let sourceDigest: String?
    let privateTarget: Bool

    init(id: String? = nil, severity: Severity, file: URL? = nil, line: Int? = nil, message: String,
         title: String = "", advice: String = "", excerpt: String? = nil, replacement: String? = nil,
         sourceDigest: String? = nil, guidance: TeXDiagnosticAdvice? = nil, privateTarget: Bool = false) {
        let identity = [severity.rawValue, file?.path ?? "", String(line ?? 0), message].joined(separator: "\0")
        self.id = id ?? Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
        self.severity = severity
        self.file = file
        self.line = line
        self.rawMessage = message
        self.guidance = guidance ?? .custom(title, advice)
        self.excerpt = excerpt
        self.replacement = replacement
        self.sourceDigest = sourceDigest
        self.privateTarget = privateTarget
    }
}

enum TeXDiagnostics {
    private static let limit = 24
    private static let location = try! NSRegularExpression(pattern: #"^(.+?):([0-9]{1,9}):[ \t]+(.+)$"#)
    private static let compact = try! NSRegularExpression(pattern: #"^(.+?):([0-9]{1,9}):(.+)$"#)
    private static let oldLine = try! NSRegularExpression(pattern: #"^l\.\s*([0-9]{1,9})\b"#)
    private static let terminalLine = try! NSRegularExpression(pattern: #"(?i)\bon input line\s+([0-9]{1,9})\.?$"#)
    private static let classic = try! NSRegularExpression(
        pattern: #"(?i)^(?:LaTeX(?: Font)?|Package [^:]+|Class [^:]+|pdfTeX|XeTeX) (Warning|Error):"#)
    private static let ansi = try! NSRegularExpression(pattern: #"\x1B\[[0-9;]*[mK]"#)

    private struct Entry: Hashable {
        let severity: TeXDiagnostic.Severity
        let path: String?
        let number: Int?
        let message: String
    }

    static func parse(log: String, main: URL, failed: Bool) -> [TeXDiagnostic] {
        let tail = String(log.suffix(131_072))
        let plain = ansi.stringByReplacingMatches(in: tail, range: NSRange(location: 0, length: tail.utf16.count),
                                                  withTemplate: "")
        let rows = plain.split(whereSeparator: \.isNewline).suffix(4096).map {
            String($0.prefix(4096)).trimmingCharacters(in: .whitespaces)
        }
        var errors = [Entry]()
        var warnings = [Entry]()
        var seen = Set<Entry>()
        for index in rows.indices {
            guard let entry = read(rows, at: index), !noise(entry.message) else { continue }
            if entry.severity == .warning && warnings.count == limit { continue }
            guard seen.insert(entry).inserted else { continue }
            if entry.severity == .error { errors.append(entry) } else { warnings.append(entry) }
            if errors.count == limit { break }
        }
        // A Tectonic location may be followed by the raw TeX ! / l. excerpt.
        // Never turn that echo into a second error pointing at the main file.
        let located = errors.filter { $0.path != nil && $0.number != nil }
        if !located.isEmpty {
            errors = errors.filter { entry in
                if entry.path != nil { return true }
                return !located.contains { $0.number == entry.number || $0.message == entry.message }
            }
        }
        if failed && errors.isEmpty {
            let fallback = rows.first { !$0.isEmpty && !$0.hasPrefix("note:") && !$0.hasPrefix("warning:") &&
                !$0.hasPrefix("LaTeX Warning:") && !noise($0) }
            errors.append(Entry(severity: .error, path: nil, number: nil,
                                message: String((fallback ?? "").prefix(1024))))
        }
        var sources = TeXDiagnosticSources(main: main)
        var ids = Set<String>()
        return (errors + warnings).prefix(limit).compactMap { entry in
            let source = sources.resolve(path: entry.path, line: entry.number)
            let issue = TeXDiagnosticAdvice.describe(entry.message, severity: entry.severity, source: source)
            return ids.insert(issue.id).inserted ? issue : nil
        }
    }

    private static func read(_ rows: [String], at index: Int) -> Entry? {
        let raw = rows[index]
        let line = raw.lowercased()
        guard !line.hasPrefix("note:") else { return nil }
        let severity: TeXDiagnostic.Severity
        let payload: String
        let isClassic: Bool
        if line.hasPrefix("error:") || line.hasPrefix("warning:") {
            severity = line.hasPrefix("error:") ? .error : .warning
            payload = String(raw.dropFirst(severity.rawValue.count + 1)).trimmingCharacters(in: .whitespaces)
            isClassic = payload.hasPrefix("!")
        } else if raw.hasPrefix("!") {
            severity = .error
            payload = raw
            isClassic = true
        } else if let match = classic.groups(in: raw) {
            severity = match[1].lowercased() == "error" ? .error : .warning
            payload = raw
            isClassic = true
        } else if location.groups(in: raw) != nil {
            severity = line.contains("warning:") ? .warning : .error
            payload = raw
            isClassic = false
        } else { return nil }

        if !isClassic, let fields = location.groups(in: payload) ?? compact.groups(in: payload) {
            return Entry(severity: severity, path: fields[1], number: positive(fields[2]),
                         message: String(fields[3].prefix(1500)))
        }
        let message = payload.hasPrefix("!") ? String(payload.dropFirst()).trimmingCharacters(in: .whitespaces) : payload
        guard !message.isEmpty else { return nil }
        let follow = isClassic ? followingLine(rows, start: index+1) : nil
        let number = follow ?? terminalLine.groups(in: message).flatMap { positive($0[1]) }
        return Entry(severity: severity, path: nil, number: number, message: String(message.prefix(1500)))
    }

    private static func followingLine(_ rows: [String], start: Int) -> Int? {
        for row in rows.dropFirst(start).prefix(12) {
            if let match = oldLine.groups(in: row) { return positive(match[1]) }
            if row.hasPrefix("!") || row.hasPrefix("error:") || row.hasPrefix("warning:") ||
                classic.groups(in: row) != nil { break }
        }
        return nil
    }

    private static func positive(_ text: String) -> Int? {
        guard let value = Int(text), value > 0 else { return nil }
        return value
    }

    private static func noise(_ message: String) -> Bool {
        let lower = message.lowercased()
        return ["warnings were issued by the tex engine", "halted on potentially-recoverable error",
                "aborting due to previous errors", "no output pdf file produced",
                "something bad happened inside xetex", "the xetex engine had an unrecoverable error",
                "there were multiply-defined labels", "there were undefined references",
                "there were undefined citations", "label(s) may have changed",
                "rerun to get cross-references right"].contains { lower.contains($0) }
    }
}

extension NSRegularExpression {
    func groups(in input: String) -> [String]? {
        let text = input as NSString
        guard let match = firstMatch(in: input, range: NSRange(location: 0, length: text.length)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            let span = match.range(at: index)
            return span.location == NSNotFound ? "" : text.substring(with: span)
        }
    }
}

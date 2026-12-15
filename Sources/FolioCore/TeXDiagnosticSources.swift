import Darwin
import Foundation
import CryptoKit

struct TeXDiagnosticSource {
    let file: URL?
    let line: Int?
    let excerpt: String?
    let preceding: [Int: String]
    let digest: String?
    let privateLines: IndexSet

    var privateTarget: Bool { line.map(privateLines.contains) ?? false }
    var shareableLines: [Int: String] { preceding.filter { !privateLines.contains($0.key) } }

    static let unknown = Self(file: nil, line: nil, excerpt: nil, preceding: [:], digest: nil, privateLines: [])
}

/// Diagnostics originate in untrusted compiler output. Open only the exact
/// project-relative file named by the log. Never guess by searching basenames.
struct TeXDiagnosticSources {
    private let main: URL
    private struct Document {
        let text: String
        let digest: String
        let privateLines: IndexSet
    }
    private var documents = [URL: Document]()
    private var remaining = 12 * 1024 * 1024

    init(main: URL) { self.main = main.standardizedFileURL }

    // Check the exact UTF-8 file, including lines other than the one being changed.
    static func matches(_ item: TeXDiagnostic, expectedText: String? = nil) -> Bool {
        guard let file = item.file, let expected = item.sourceDigest else { return false }
        var sources = Self(main: file)
        guard let actual = sources.read(file), actual.digest == expected else { return false }
        return expectedText.map { actual.text.utf8.elementsEqual($0.utf8) } ?? true
    }

    mutating func resolve(path: String?, line: Int?) -> TeXDiagnosticSource {
        guard path != nil || line != nil,
              let target = projectFile(path), let document = read(target) else { return .unknown }
        guard let line, (1...200_000).contains(line) else {
            return TeXDiagnosticSource(file: target, line: nil, excerpt: nil, preceding: [:], digest: document.digest, privateLines: [])
        }
        var nearby = [Int: String]()
        var index = 0
        document.text.enumerateLines { current, stop in
            index += 1
            if index >= line - 128, current.utf8.count <= 4096 { nearby[index] = current }
            if index >= line { stop = true }
        }
        return TeXDiagnosticSource(file: target, line: line, excerpt: nearby[line], preceding: nearby,
                                   digest: document.digest, privateLines: document.privateLines)
    }

    private func projectFile(_ path: String?) -> URL? {
        guard main.isFileURL, [nil, "", "localhost"].contains(main.host), !main.path.utf8.contains(0) else { return nil }
        var raw = (path ?? main.lastPathComponent).trimmingCharacters(in: .whitespaces)
        if raw.count >= 2, raw.first == "\"", raw.last == "\"" { raw.removeFirst(); raw.removeLast() }
        guard !raw.isEmpty, !raw.contains("://"), !raw.contains("\\"),
              raw.rangeOfCharacter(from: .controlCharacters) == nil,
              !raw.split(separator: "/").contains("..") else { return nil }
        let root = main.deletingLastPathComponent()
        let relative: String
        if raw.hasPrefix("/") {
            let prefix = root.path + "/"
            if raw.hasPrefix(prefix) { relative = String(raw.dropFirst(prefix.count)) }
            else {
                let temp = Portable.temp.standardizedFileURL.path + "/"
                guard raw.hasPrefix(temp) else { return nil }
                let parts = raw.dropFirst(temp.count).split(separator: "/", maxSplits: 2)
                guard parts.count == 3, parts[0].hasPrefix("Folio-build-"), parts[1] == "source" else { return nil }
                relative = String(parts[2])
            }
        } else {
            relative = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
        }
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...32).contains(components.count), components.allSatisfy({
            !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255
        }) else { return nil }
        let file = root.appendingPathComponent(relative, isDirectory: false)
        let target = file.pathExtension.isEmpty ? file.appendingPathExtension("tex") : file
        guard Workspace.editable.contains(target.pathExtension.lowercased()),
              target.pathComponents.starts(with: root.pathComponents) else { return nil }
        return target
    }

    private mutating func read(_ file: URL) -> Document? {
        if let value = documents[file] { return value }
        guard documents.count < 12, remaining > 0, (try? Portable.requireLocal(file)) != nil else { return nil }
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_size >= 0, info.st_size <= min(remaining, 8 * 1024 * 1024) else { return nil }
        let count = Int(info.st_size)
        remaining -= count
        guard let bytes = try? handle.read(upToCount: count + 1), bytes.count == count,
              !bytes.contains(0), let value = String(data: bytes, encoding: .utf8) else { return nil }
        let document = Document(text: value, digest: Data(SHA256.hash(data: bytes)).base64EncodedString(),
                                privateLines: DiagnosticPrivateBlocks.lines(in: value))
        documents[file] = document
        return document
    }
}

/// A three-line excerpt cannot tell whether it starts inside an author declaration
/// or a comment. Scan from the beginning and keep only the affected line numbers.
final class DiagnosticPrivateBlocks {
    private static let token = try! NSRegularExpression(
        pattern: #"\\(?:(begin|end)\s*\{(comment|acks|acknowledg(?:e)?ments?|authors?|affiliations?)\}|(authors?|authornote|authorrunning|shortauthors|affil|affiliation|institute|institution|address|email|orcid|thanks|acknowledg(?:e)?ments?|ieeeauthorblock[an]|authorinfo|correspondingauthor)\b|.)|[%{}\[\]]"#,
        options: .caseInsensitive
    )
    private var environment: String?
    private var argument = false
    private var braces = 0
    private var brackets = 0
    private var active: Bool { environment != nil || argument }

    static func lines(in text: String) -> IndexSet {
        let scanner = DiagnosticPrivateBlocks()
        var number = 0
        var hidden = IndexSet()
        text.enumerateLines { line, stop in
            number += 1
            if scanner.protects(line) { hidden.insert(number) }
            if number == 200_000 || Task.isCancelled { stop = true }
        }
        return hidden
    }

    private func protects(_ line: String) -> Bool {
        guard active || line.utf8.contains(92) else { return false }
        var protect = active
        let raw = line as NSString
        Self.token.enumerateMatches(in: line, range: NSRange(location: 0, length: raw.length)) { match, _, stop in
            guard let match else { return }
            let token = raw.substring(with: match.range)
            if token == "%" { stop.pointee = true; return }
            if match.range(at: 1).location != NSNotFound {
                let name = raw.substring(with: match.range(at: 2)).lowercased()
                let begin = raw.substring(with: match.range(at: 1)).lowercased() == "begin"
                if begin && self.environment == nil { self.environment = name }
                if !begin && self.environment == name { self.environment = nil }
            } else if self.environment == nil {
                if self.argument { self.consume(token) }
                else if match.range(at: 3).location != NSNotFound { self.argument = true }
            }
            protect = protect || self.active
        }
        return protect
    }

    // Escaped braces, brackets, and percent signs are consumed as control symbols.
    private func consume(_ token: String) {
        switch token {
        case "[" where braces == 0: brackets += 1
        case "]" where brackets > 0: brackets -= 1
        case "{" where brackets == 0: braces += 1
        case "}" where braces > 0:
            braces -= 1
            if braces == 0 { argument = false }
        default: break
        }
    }
}

import Darwin
import Foundation

/// Only project-relative names and a short window from the diagnosed TeX file
/// enter the prompt. The compiler's working directory never appears in it.
struct DiagnosticContext: Encodable, Sendable {
    let main: String
    let source: String?
    let paths: [String]
    let lines: [String]

    static func collect(main: URL, item: TeXDiagnostic) -> Self {
        let empty = Self(main:DiagnosticHint.redaction, source:nil, paths:[], lines:[])
        guard !item.privateTarget, !Task.isCancelled, (try? Portable.requireLocal(main)) != nil else { return empty }
        var project = DiagnosticProject(root:main.deletingLastPathComponent())
        guard let entry = project.existing(main), DiagnosticProject.isTeX(entry) else { return empty }
        let source = item.file.flatMap { project.existing($0) }
        let window = project.window(main:main, source:source, item:item)
        let chain = project.chain(from:entry, to:source)
        guard !Task.isCancelled else { return empty }
        var paths = chain
        if let missing = project.missingFile(item.message) { paths.append(missing) }
        if let source, DiagnosticProject.isTeX(source), let focus = item.line, window[focus] != nil {
            let region = Self.figureRegion(window, focus:focus)
            var directories: [String]?
            var probes = 0
            for index in region {
                guard !Task.isCancelled else { return empty }
                if paths.count >= 14 || probes >= 24 { break }
                guard let line = window[index], line.utf8.contains(92), let body = Self.safeLine(line),
                      DiagnosticProject.containsPathCommand(body) else { continue }
                if directories == nil, body.contains(#"\includegraphics"#) {
                    directories = project.graphicPaths(chain, before:index)
                }
                paths += project.references(in:body, from:source, includeInput:index == focus,
                                            directories:directories ?? [], probes:&probes)
            }
            if Self.citation(item.message, line:window[focus] ?? "") {
                for name in chain where DiagnosticProject.isTeX(name) {
                    paths += project.directives(name).bibliography
                }
            }
        }
        guard !Task.isCancelled else { return empty }
        var seen = Set<String>()
        let names = Array(paths.filter { seen.insert($0).inserted }.prefix(14))
        return Self(main:entry, source:source, paths:names, lines:Self.context(window, item:item))
    }

    private static let figureMarker = try! NSRegularExpression(
        pattern:#"(?<!\\)\\(begin|end)\s*\{figure\*?\}"#)

    // Captions can precede or follow their images. Stop at the enclosing
    // float's boundary, including when the end command has the wrong star.
    private static func figureRegion(_ window:[Int:String], focus:Int) -> ClosedRange<Int> {
        var first: Int?
        let single = focus...focus
        for n in max(1,focus - 124)...(focus + 64) {
            guard !Task.isCancelled else { return single }
            guard let raw = window[n] else {
                if n > focus { break }
                first = nil
                continue
            }
            guard raw.contains(#"\begin"#) || raw.contains(#"\end"#), let body = safeLine(raw) else { continue }
            let ns = body as NSString
            for m in figureMarker.matches(in:body,range:NSRange(location:0,length:ns.length)) {
                if ns.substring(with:m.range(at:1)) == "begin" {
                    if n > focus { return (first ?? focus)...focus }
                    first = n
                } else {
                    if n >= focus { return first.map { $0...n } ?? single }
                    first = nil
                }
            }
        }
        return (first ?? focus)...focus
    }

    private static func citation(_ message: String, line: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("citation") || lower.contains("bibtex") || lower.contains("bibliograph") ||
            line.range(of:#"\\(?:[a-zA-Z]*cite[a-zA-Z]*|bibliography|addbibresource)\b"#, options:.regularExpression) != nil
    }

    private static func opening(_ message: String, before focus: Int) -> Int? {
        guard let value = start.groups(in:message), let number = Int(value[1]),
              number > 0 && number < focus else { return nil }
        return number
    }

    private static let start = try! NSRegularExpression(
        pattern:#"\\begin\s*\{[^{}]+\}\s+on input line\s+([0-9]{1,6})\b"#)

    static func withoutComment(_ raw: String) -> String {
        var escaped = false
        let content = raw.prefix { char in
            if char == "%" && !escaped { return false }
            escaped = char == "\\" && !escaped
            return true
        }
        return String(content)
    }

    static func safeLine(_ raw: String) -> String? {
        guard raw.utf8.count <= 4096, DiagnosticHint.canShare(raw) else { return nil }
        let line = withoutComment(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.contains(#"\verb"#) else { return nil }
        return line
    }

    /// Apply the same protection at the serialization boundary as during discovery.
    func filteredForRequest() -> Self {
        guard DiagnosticProject.validName(main) else {
            return Self(main: DiagnosticHint.redaction, source: nil, paths: [], lines: [])
        }
        let safeSource = source.flatMap { DiagnosticProject.validName($0) ? $0 : nil }
        let safePaths = paths.filter(DiagnosticProject.validName).prefix(14)
        let safeLines = lines.prefix(8).compactMap(Self.safeLine).filter { !DiagnosticProject.containsPathCommand($0) }
        return Self(main: main, source: safeSource, paths: Array(safePaths), lines: safeSource == nil ? [] : safeLines)
    }

    private static func context(_ window:[Int:String], item:TeXDiagnostic) -> [String] {
        guard let focus = item.line, window[focus] != nil else { return [] }
        let first = opening(item.message, before:focus)
        return window.keys.sorted().compactMap { n in
            guard abs(n-focus) <= 3 || n == first, let raw = window[n], let line = safeLine(raw) else { return nil }
            // Resource names are supplied separately after path validation. Do not
            // expose neighbouring input directives or unrelated figure paths.
            if DiagnosticProject.containsPathCommand(line) { return nil }
            return "\(n): " + String(line.prefix(320))
        }
    }

    fileprivate static func beginLine(_ message:String, before line:Int) -> Int? { opening(message,before:line) }
}

private struct DiagnosticProject {
    let root: URL
    private var remaining = 4 * 1024 * 1024
    private var visited = [String: Directives]()
    private static let documents = Set(["tex","ltx","bib","sty","cls","bst","tikz","pgf","csv","dat"])
    private static let graphics = ["pdf","png","jpg","jpeg","eps","svg"]
    private static let allowed = documents.union(graphics)
    private static let pathCommand = try! NSRegularExpression(
        pattern:#"\\(input|include|subfile|bibliography|addbibresource|includegraphics|pgfplotstableread|csvreader)\*?\s*(?:\[[^\]]*\]\s*)?\{([^{}\\%\r\n]+)\}"#)
    private static let missing = try! NSRegularExpression(
        pattern:#"(?i)(?:file|image|picture|graphic)\s+(?:named\s+)?['"\x60‘“]([^'"\x60’”\r\n]+)['"\x60’”]"#)

    private static let graphicsCommand = try! NSRegularExpression(
        pattern:#"(?<!\\)\\graphicspath\s*\{\s*((?:\{[^{}\\\r\n]*\}\s*)+)\}"#)

    struct Directives {
        var inputs = [String]()
        var includedAt = [String:Int]()
        var bibliography = [String]()
        var graphicPaths = [(line:Int, paths:[String])]()
    }

    init(root: URL) { self.root = root.standardizedFileURL }

    static func isTeX(_ name:String) -> Bool {
        ["tex","ltx"].contains((name as NSString).pathExtension.lowercased())
    }

    static func containsPathCommand(_ line:String) -> Bool {
        line.range(of:#"\\(?:input|include|includegraphics|subfile|bibliography|addbibresource|pgfplotstableread|csvreader|import|graphicspath)\b"#,
                   options:.regularExpression) != nil
    }

    func existing(_ url:URL) -> String? {
        guard url.isFileURL, [nil, "", "localhost"].contains(url.host),
              !url.pathComponents.contains(".."), url.pathComponents.starts(with:root.pathComponents) else { return nil }
        let name = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator:"/")
        return checked(name, missing:false)
    }

    static func validName(_ name: String) -> Bool {
        guard name.utf8.count <= 480, allowed.contains((name as NSString).pathExtension.lowercased()),
              DiagnosticHint.canShare(name),
              name.range(of: #"\A[\p{L}\p{M}\p{N}_()@+ /.-]+\z"#, options: .regularExpression) != nil else { return false }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return (1...16).contains(parts.count) && parts.allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 255 && TransferTree.supported(String($0))
        }
    }

    private func checked(_ value:String, missing:Bool) -> String? {
        let trimmed = value.trimmingCharacters(in:.whitespaces)
        let name = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        guard !Task.isCancelled, Self.validName(name) else { return nil }
        let parts = name.split(separator:"/",omittingEmptySubsequences:false)
        var path = root.path
        var info = stat()
        for (index, component) in parts.enumerated() {
            path += "/" + component
            guard lstat(path, &info) == 0 else { return missing && errno == ENOENT ? name : nil }
            if index < parts.count - 1 {
                guard info.st_mode & S_IFMT == S_IFDIR else { return nil }
            } else if info.st_mode & S_IFMT != S_IFREG || info.st_nlink != 1 { return nil }
        }
        return name
    }

    func missingFile(_ message:String) -> String? {
        let lower = message.lowercased()
        guard ["not found", "can't find", "cannot find", "no such file", "could not find", "unable to load"]
            .contains(where: { lower.contains($0) }), let name = Self.missing.groups(in:message)?[1] else { return nil }
        return checked(name,missing:true)
    }

    func window(main:URL, source:String?, item:TeXDiagnostic) -> [Int:String] {
        guard !Task.isCancelled, let source, Self.isTeX(source), let line = item.line, (1...200_000).contains(line) else { return [:] }
        var files = TeXDiagnosticSources(main:main)
        let latest = files.resolve(path:source,line:min(line + 3,200_000))
        var lines = latest.shareableLines
        guard latest.file == item.file, let current = lines[line],
              item.sourceDigest == nil || latest.digest == item.sourceDigest,
              item.excerpt.map({ current.utf8.elementsEqual($0.utf8) }) ?? true else { return [:] }
        if !Task.isCancelled, line < 199_997 {
            let ahead = files.resolve(path:source,line:min(line + 64,200_000))
            lines.merge(ahead.shareableLines) { earlier, _ in earlier }
        }
        if let start = DiagnosticContext.beginLine(item.message,before:line), lines[start] == nil {
            lines[start] = files.resolve(path:source,line:start).shareableLines[start]
        }
        return lines
    }

    /// Breadth-first search through literal TeX imports only. The first route is
    /// the shortest, and no branch we ruled out is exposed in the result.
    mutating func chain(from main:String, to source:String?) -> [String] {
        guard let source, source != main else { return [main] }
        guard Self.isTeX(source) else { return [main,source] }
        var paths = [[main]]
        var seen: Set<String> = [main]
        var cursor = 0
        while !Task.isCancelled && cursor < paths.count && cursor < 24 {
            let path = paths[cursor]
            cursor += 1
            guard path.count < 7, let tail = path.last else { continue }
            for name in directives(tail).inputs {
                if name == source { return path + [name] }
                if paths.count < 48 && seen.insert(name).inserted { paths.append(path + [name]) }
            }
        }
        return [main,source]
    }

    mutating func directives(_ name:String) -> Directives {
        if let cached = visited[name] { return cached }
        guard visited.count < 28, let text = readTeX(name) else { return Directives() }
        var result = Directives()
        let hidden = DiagnosticPrivateBlocks.lines(in: text)
        var literal = false
        let folder = (name as NSString).deletingLastPathComponent
        let lookup = self
        var number = 0
        text.enumerateLines { raw, stop in
            number += 1
            if Task.isCancelled || result.inputs.count >= 64 || result.bibliography.count >= 12 { stop = true; return }
            guard !hidden.contains(number), Self.mayContainDirective(raw), let line = DiagnosticContext.safeLine(raw) else { return }
            if line.range(of:#"\\begin\{(?:verbatim\*?|lstlisting|minted|comment)\}"#,options:.regularExpression) != nil { literal = true }
            if line.range(of:#"\\end\{(?:verbatim\*?|lstlisting|minted|comment)\}"#,options:.regularExpression) != nil { literal = false; return }
            guard !literal else { return }
            if result.graphicPaths.count < 24, let directories = Self.directories(line) {
                result.graphicPaths.append((number,directories))
            }
            for (command,argument) in Self.commands(line) {
                switch command {
                case "input","include","subfile":
                    if let input = lookup.input(argument, folder:folder), result.includedAt[input] == nil {
                        result.inputs.append(input)
                        result.includedAt[input] = number
                    }
                case "bibliography","addbibresource":
                    for bib in argument.split(separator:",").prefix(8) {
                        let path = String(bib).trimmingCharacters(in:.whitespaces)
                        if let file = lookup.checked(path.hasSuffix(".bib") ? path : path + ".bib",missing:false) {
                            result.bibliography.append(file)
                        }
                    }
                default: continue
                }
            }
        }
        visited[name] = result
        return result
    }

    private static func mayContainDirective(_ raw: String) -> Bool {
        guard raw.utf8.count <= 4096, raw.utf8.contains(92) else { return false }
        return raw.contains(#"\input"#) || raw.contains(#"\include{"#) || raw.contains(#"\include "#) ||
            raw.contains("\\include\t") || raw.contains(#"\subfile"#) || raw.contains(#"\graphicspath"#) ||
            raw.contains(#"\bibliography"#) || raw.contains(#"\addbibresource"#) ||
            raw.contains("verbatim") || raw.contains("lstlisting") || raw.contains("minted") || raw.contains("comment")
    }

    private static func directories(_ line: String) -> [String]? {
        guard line.contains(#"\graphicspath"#), let body = graphicsCommand.groups(in:line)?[1] else { return nil }
        return body.split(separator:"{").prefix(8).compactMap { arg in
            let dir = String(arg.prefix { $0 != "}" }).trimmingCharacters(in:.whitespaces)
            guard !dir.isEmpty, !dir.hasPrefix("/"), !dir.contains(".."), dir.utf8.count <= 240 else { return nil }
            return dir.hasSuffix("/") ? dir : dir + "/"
        }
    }

    mutating func graphicPaths(_ chain:[String], before line:Int) -> [String] {
        var paths = [String]()
        for (i,name) in chain.enumerated() {
            guard !Task.isCancelled else { return [] }
            let data = directives(name)
            let stop = i + 1 < chain.count ? (data.includedAt[chain[i + 1]] ?? 0) : line
            if let setting = data.graphicPaths.last(where:{ $0.line <= stop }) { paths = setting.paths }
        }
        return paths
    }

    private static func commands(_ line:String) -> [(String,String)] {
        let ns = line as NSString
        return pathCommand.matches(in:line,range:NSRange(location:0,length:ns.length)).prefix(16).compactMap { match in
            if match.range.location > 0 && ns.character(at:match.range.location - 1) == 92 { return nil }
            return (ns.substring(with:match.range(at:1)),ns.substring(with:match.range(at:2)))
        }
    }

    private func input(_ path:String, folder:String) -> String? {
        let tex = (path as NSString).pathExtension.isEmpty ? path + ".tex" : path
        guard Self.isTeX(tex) else { return nil }
        if let existing = checked(tex,missing:false) { return existing }
        guard !folder.isEmpty else { return nil }
        return checked(folder + "/" + tex,missing:false)
    }

    func references(in line:String, from source:String, includeInput:Bool,
                    directories:[String], probes:inout Int) -> [String] {
        var names = [String]()
        for (command,argument) in Self.commands(line) {
            guard !Task.isCancelled, probes < 24 else { break }
            probes += 1
            if command == "includegraphics" {
                if let image = imagePath(argument, directories:directories) { names.append(image) }
            } else if includeInput && ["input","include","subfile"].contains(command),
                      let path = input(argument,folder:(source as NSString).deletingLastPathComponent) {
                names.append(path)
            } else if ["pgfplotstableread","csvreader"].contains(command),
                      let path = checked(argument,missing:false) { names.append(path) }
        }
        return names
    }

    private func imagePath(_ argument:String, directories:[String]) -> String? {
        let path = argument.trimmingCharacters(in:.whitespaces)
        let ext = (path as NSString).pathExtension.lowercased()
        guard !path.hasPrefix("/"), !path.isEmpty, ext.isEmpty || Self.graphics.contains(ext) else { return nil }
        let names = ext.isEmpty ? Self.graphics.map { path + "." + $0 } : [path]
        for directory in [""] + directories {
            for name in names {
                guard !Task.isCancelled else { return nil }
                if let image = checked(directory + name, missing:false) { return image }
            }
        }
        return nil
    }

    /// The navigation reader handles the source excerpt. Parent discovery only
    /// needs small TeX files and never reads referenced images or bibliography data.
    private mutating func readTeX(_ name: String) -> String? {
        guard !Task.isCancelled, Self.isTeX(name), remaining > 0 else { return nil }
        let path = root.appendingPathComponent(name,isDirectory:false)
        let fd = open(path.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= min(remaining,1_048_576) else { return nil }
        let bytes = Int(info.st_size)
        remaining -= bytes
        guard let data = try? handle.read(upToCount:bytes + 1), data.count == bytes, !data.contains(0) else { return nil }
        return String(data:data,encoding:.utf8)
    }
}

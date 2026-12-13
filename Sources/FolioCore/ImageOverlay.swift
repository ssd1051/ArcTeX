import Foundation

/// Resolve literal images in the private, per-build source view. Never edit a
/// project file, even when every directory below the entry is a symlink.
enum ImageOverlay {
    private struct Reference {
        let image: URL
        let range: NSRange
    }
    private struct File {
        let relative: String
        let source: String
        let references: [Reference]
    }

    static func prepare(main: URL, staged: URL, binary: URL, cache: URL) async throws -> Int {
        try Task.checkCancellation()
        let root = main.deletingLastPathComponent().resolvingSymlinksInPath()
        let parent = staged.deletingLastPathComponent()
        guard let metadata = try? FileManager.default.attributesOfItem(atPath: parent.path),
              metadata[.type] as? FileAttributeType == .typeDirectory else { return 0 }
        let overlay = parent.resolvingSymlinksInPath()
        guard main.isFileURL, staged.isFileURL, main.lastPathComponent == staged.lastPathComponent,
              !overlay.pathComponents.starts(with: root.pathComponents),
              !root.pathComponents.starts(with: overlay.pathComponents),
              let source = try? Workspace.read(staged) else { return 0 }
        let files = try findFiles(root: root, entry: main.lastPathComponent, source: source)
        let images = Set(files.flatMap { $0.references.map(\.image) })
        guard !images.isEmpty else { return 0 }
        let aliases = try await cacheImages(images, binary: binary, cache: cache, overlay: overlay)
        for file in files {
            try Task.checkCancellation()
            guard let rewritten = replaceReferences(file, aliases: aliases) else { continue }
            try write(rewritten, relative: file.relative, source: root, overlay: overlay)
        }
        return aliases.count
    }

    private static func findFiles(root: URL, entry: String, source: String) throws -> [File] {
        var files: [File] = []
        var pending = [entry]
        var seen: Set<String> = []
        var bytes = 0
        while let relative = pending.popLast(), seen.count < 256, bytes < 16_777_216 {
            try Task.checkCancellation()
            guard seen.insert(relative).inserted else { continue }
            let url = root.appendingPathComponent(relative)
            guard let text = relative == entry ? source : (try? Workspace.read(url)) else { continue }
            bytes += text.utf8.count
            // Literal TeX in listings and verbatim examples must stay literal.
            guard !text.contains(#"\verb"#), !text.contains(#"\begin{verbatim"#),
                  !text.contains(#"\begin{minted}"#), !text.contains(#"\begin{lstlisting}"#) else { continue }
            pending.append(contentsOf: inputs(in: text, root: root))
            let refs = references(in: text, root: root)
            if !refs.isEmpty { files.append(File(relative: relative, source: text, references: refs)) }
        }
        return files
    }

    // Skip escaped percent signs, escaped backslashes and commented-out imports.
    private static let inputPattern = try! NSRegularExpression(
        pattern: #"\\[\\%]|%[^\r\n]*|\\(?:input|include)\s*\{([^{}\\%\r\n]+)\}"#)
    private static func inputs(in text: String, root: URL) -> [String] {
        let str = text as NSString
        return inputPattern.matches(in: text, range: NSRange(location: 0, length: str.length)).compactMap {
            let range = $0.range(at: 1)
            guard range.location != NSNotFound else { return nil }
            let raw = str.substring(with: range)
            let name = (raw as NSString).pathExtension.isEmpty ? raw + ".tex" : raw
            guard name.lowercased().hasSuffix(".tex") else { return nil }
            return existing(name, root: root)
        }
    }

    private static let specialOption = try! NSRegularExpression(
        pattern: #"(?:\[|,)\s*(?:bb\w*|viewport|trim|clip|page\w*|type|ext|read|command|draft|decodearray)(?=\s*(?:=|,|\]))"#)
    private static func references(in text: String, root: URL) -> [Reference] {
        let str = text as NSString
        return FigureEdit.images(in: text).compactMap { image in
            guard image.path.lowercased().hasSuffix(".png"),
                  let path = existing(image.path, root: root),
                  specialOption.firstMatch(in: text, range: image.range) == nil else { return nil }
            let size = image.path.utf16.count
            let range = NSRange(location: NSMaxRange(image.range) - size - 1, length: size)
            guard range.location >= image.range.location, str.substring(with: range) == image.path else { return nil }
            return Reference(image: root.appendingPathComponent(path), range: range)
        }
    }

    private static func existing(_ path: String, root: URL) -> String? {
        let name = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...16).contains(parts.count), !name.utf8.contains(0),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "~#$%{}\\^&:\n\r")) == nil else { return nil }
        var file = root
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty, !part.hasPrefix(".") else { return nil }
            file.appendPathComponent(String(part))
            let type = try? FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
            guard type == (index == parts.count - 1 ? .typeRegular : .typeDirectory) else { return nil }
        }
        return name
    }

    private static func cacheImages(_ images: Set<URL>, binary: URL, cache: URL, overlay: URL) async throws -> [URL: String] {
        let fm = FileManager.default
        var aliases: [URL: String] = [:]
        var installed: [URL: String] = [:]
        // Read a bounded number of images at a time even on a cold cache.
        var queue = images.prefix(128).makeIterator()
        try await withThrowingTaskGroup(of: (URL, URL?).self) { group in
            func enqueue(_ input: URL) {
                group.addTask {
                    try Task.checkCancellation()
                    guard let png = largeImage(input) else { return (input, nil) }
                    do { return (input, try await PNGCache.wrapped(png, binary: binary, cache: cache)) }
                    catch is CancellationError { throw CancellationError() }
                    catch { return (input, nil) } // Optional cache. Tectonic can still read the original.
                }
            }
            for _ in 0..<2 { if let input = queue.next() { enqueue(input) } }
            while let (input, cached) = try await group.next() {
                try Task.checkCancellation()
                if let next = queue.next() { enqueue(next) }
                guard let cached else { continue }
                if let name = installed[cached] { aliases[input] = name; continue }
                let name = "folio-image-" + cached.lastPathComponent
                guard name.range(of: #"^folio-image-[a-f0-9]{64}\.pdf$"#, options: .regularExpression) != nil else { continue }
                let destination = overlay.appendingPathComponent(name)
                do { try fm.createSymbolicLink(at: destination, withDestinationURL: cached) }
                catch { continue }
                installed[cached] = name
                aliases[input] = name
            }
        }
        return aliases
    }

    private static func largeImage(_ url: URL) -> Data? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1_024 * 1_024,
              let bytes = try? Data(contentsOf: url), bytes.count >= 24 else { return nil }
        let width = bytes[16..<20].reduce(0) { $0 * 256 + Int($1) }
        let height = bytes[20..<24].reduce(0) { $0 * 256 + Int($1) }
        guard width <= 16_384, height <= 16_384, width * height >= 512 * 1_024 else { return nil }
        return bytes
    }

    private static func replaceReferences(_ file: File, aliases: [URL: String]) -> String? {
        let text = file.source as NSString
        var chunks: [String] = []
        var cursor = 0
        for ref in file.references {
            guard let name = aliases[ref.image], ref.range.location >= cursor else { continue }
            chunks.append(text.substring(with: NSRange(location: cursor, length: ref.range.location - cursor)))
            chunks.append(name)
            cursor = NSMaxRange(ref.range)
        }
        guard cursor > 0 else { return nil }
        chunks.append(text.substring(from: cursor))
        return chunks.joined()
    }

    private static func write(_ contents: String, relative: String, source: URL, overlay: URL) throws {
        let fm = FileManager.default
        let components = relative.split(separator: "/")
        var original = source
        var parent = overlay
        for part in components.dropLast() {
            original.appendPathComponent(String(part))
            parent.appendPathComponent(String(part))
            let attr = try fm.attributesOfItem(atPath: parent.path)
            if attr[.type] as? FileAttributeType == .typeSymbolicLink {
                guard parent.resolvingSymlinksInPath().path == original.path else {
                    throw UserIssue(L("The temporary folder points to an unexpected location.", "临时目录指向异常。"))
                }
                try detach(parent, from: original)
            }
            guard try fm.attributesOfItem(atPath: parent.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw UserIssue(L("Could not recreate the figure path in the temporary folder.", "无法在临时目录中重建插图路径。"))
            }
        }
        let destination = overlay.appendingPathComponent(relative, isDirectory: false)
        let local = parent.appendingPathComponent(".folio-\(UUID().uuidString)")
        try Data(contents.utf8).write(to: local, options: .withoutOverwriting)
        // rename replaces the directory entry itself, never the target of a symlink or hard link.
        guard rename(local.path, destination.path) == 0 else {
            throw UserIssue(L("Could not write the temporary figure reference.", "写入临时插图引用失败。"))
        }
    }

    private static func detach(_ link: URL, from original: URL) throws {
        let fm = FileManager.default
        let children = try fm.contentsOfDirectory(at: original, includingPropertiesForKeys: nil)
        guard children.count <= 1_024 else {
            throw UserIssue(L("This subfolder is too large. ArcTeX will use the original figures.", "子目录过大，将使用原始插图。"))
        }
        let branch = link.deletingLastPathComponent().appendingPathComponent(".folio-\(UUID().uuidString)")
        try fm.createDirectory(at: branch, withIntermediateDirectories: false)
        for entry in children {
            try fm.createSymbolicLink(at: branch.appendingPathComponent(entry.lastPathComponent), withDestinationURL: entry)
        }
        // Work only inside the private overlay. Do not remove a real directory, even on error.
        guard unlink(link.path) == 0 else { throw UserIssue(L("Could not detach the temporary folder.", "无法分离临时目录。")) }
        guard rename(branch.path, link.path) == 0 else {
            try fm.createSymbolicLink(at: link, withDestinationURL: original)
            throw UserIssue(L("Could not set up the temporary figure folder.", "无法安装临时插图目录。"))
        }
    }
}

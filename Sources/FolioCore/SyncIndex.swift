import CoreGraphics
import Foundation
import zlib

/// Coordinates are PDF points measured from the top-left of the media box.
struct SyncSpot: Sendable {
    let file: URL
    let line: Int       // One-based source line.
    let page: Int       // Zero-based PDF page.
    let rect: CGRect
}

struct SyncIndex: Sendable {
    let spots: [SyncSpot]
    let inputFiles: [URL]
    private let pages: [Int: [Int]]
    private let files: [String: [Int]]

    init(spots: [SyncSpot], inputFiles: [URL]? = nil) {
        self.spots = spots
        var seen = Set<URL>()
        self.inputFiles = (inputFiles ?? spots.map(\.file)).filter { seen.insert($0).inserted }
        pages = Dictionary(grouping: spots.indices, by: { spots[$0].page })
        files = Dictionary(grouping: spots.indices, by: { spots[$0].file.path })
    }

    init?(output: URL, input: URL, original: URL) {
        let stem = input.deletingPathExtension().lastPathComponent
        let file = output.appendingPathComponent(stem + ".synctex")
        guard let bytes = Self.read(file.appendingPathExtension("gz")) ?? Self.read(file) else { return nil }
        var parser = SyncParser(input: input, original: original)
        let locations = parser.parse(bytes)
        guard !locations.isEmpty || !parser.inputFiles.isEmpty else { return nil }
        self.init(spots: locations, inputFiles: parser.inputFiles)
    }

    func source(page: Int, point: CGPoint) -> SyncSpot? {
        guard page >= 0, point.x.isFinite, point.y.isFinite, let indices = pages[page] else { return nil }
        var score = CGFloat.infinity
        var nearest: SyncSpot?
        for i in indices {
            let rect = spots[i].rect
            let dx = max(rect.minX - point.x, point.x - rect.maxX, 0)
            let dy = max(rect.minY - point.y, point.y - rect.maxY, 0)
            // Prefer an enclosing box. On ties favor the tighter text-level box,
            // not an outer table, formula or column builder.
            let distance = dx * dx + 3 * dy * dy + min(0.25, rect.width * rect.height / 100_000)
            if distance < score { score = distance; nearest = spots[i] }
        }
        return nearest
    }

    func destination(file: URL, line: Int) -> SyncSpot? {
        guard line > 0, file.isFileURL, let indices = files[file.standardizedFileURL.path] else { return nil }
        var nearest: SyncSpot?
        var delta = Int.max
        for i in indices {
            let spot = spots[i]
            let next = abs(spot.line - line)
            guard next <= delta else { continue }
            if next == delta, let existing = nearest {
                if spot.page > existing.page || spot.rect.minY > existing.rect.minY + 6 { continue }
                if spot.page == existing.page && abs(spot.rect.midY - existing.rect.midY) < 6
                    && spot.rect.width < existing.rect.width { continue }
            }
            nearest = spot
            delta = next
        }
        return nearest
    }

    // zlib handles both plain text and gzip input. Bound decompressed bytes
    // independently of the file length, and refuse symlink or pipe inputs.
    private static func read(_ url: URL) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let stream = gzopen(url.path, "rb") else { return nil }
        defer { gzclose(stream) }
        var result = Data()
        var block = [UInt8](repeating: 0, count: 64 * 1024)
        while !Task.isCancelled {
            let count = gzread(stream, &block, UInt32(block.count))
            if count == 0 { return gzeof(stream) == 1 ? result : nil }
            guard count > 0, result.count + Int(count) <= 48 * 1024 * 1024 else { return nil }
            result.append(contentsOf: block.prefix(Int(count)))
        }
        return nil
    }
}

/// Restrict SyncTeX tags to user-editable sources in the original project.
/// The compiler's temporary input tree may contain links to the original tree.
struct SyncSource {
    let file: URL
    private let location: [Int]

    init?(path: String, input: URL, original: URL) {
        guard !path.isEmpty, !path.utf8.contains(0), path.utf8.count < 4096,
              !path.split(separator: "/").contains("..") else { return nil }
        let root = original.deletingLastPathComponent().standardizedFileURL
        let work = input.deletingLastPathComponent().standardizedFileURL
        let candidate = URL(fileURLWithPath: path, relativeTo: work).standardizedFileURL
        guard let relative = Self.suffix(candidate, below: work) ?? Self.suffix(candidate, below: root)
        else { return nil }
        let resolved = relative.reduce(root) { $0.appendingPathComponent($1) }
        let file = resolved.pathExtension.isEmpty ? resolved.appendingPathExtension("tex") : resolved
        guard ["tex", "ltx", "sty", "cls", "tikz", "bbl"].contains(file.pathExtension.lowercased()),
              Self.suffix(file.resolvingSymlinksInPath(), below: root.resolvingSymlinksInPath()) != nil,
              let text = try? Workspace.read(file) else { return nil }
        self.file = file
        // XeTeX records a paragraph-closing line (often blank) on the line
        // box and the actual source lines on its internal glue/kern nodes.
        var last = 0
        var positions = [0]
        text.enumerateLines { raw, _ in
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let metadata = value.isEmpty || value.hasPrefix("%") || value.hasPrefix(#"\end{"#)
                || [#"\par"#, #"\newpage"#, #"\clearpage"#, #"\]"#, "$$"].contains(value)
            if !metadata { last = positions.count }
            positions.append(last)
        }
        positions.append(last)
        location = positions
    }

    private static func suffix(_ candidate: URL, below root: URL) -> [String]? {
        let components = candidate.pathComponents
        let base = root.pathComponents
        guard components.count > base.count, components.starts(with: base) else { return nil }
        return Array(components.dropFirst(base.count))
    }

    func line(_ number: Int) -> Int? {
        guard number > 0, number < location.count, location[number] > 0 else { return nil }
        return location[number]
    }
}

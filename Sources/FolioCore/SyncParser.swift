import CoreGraphics
import Foundation

/// Parse only the text geometry emitted by XeTeX and pdfTeX. Numeric records
/// are ASCII, so there is no Unicode allocation per word or regular expression.
struct SyncParser {
    let input: URL
    let original: URL
    private var magnification = 1000
    private var unit = 1
    private var xOffset = 0
    private var yOffset = 0
    private var scale = 1.0 / 65_781.76
    private var sources: [Int: SyncSource] = [:]
    private(set) var inputFiles: [URL] = []
    private var sawPage = false
    private var page = -1
    private var boxes: [SyncBox] = []
    private var spots: [SyncSpot] = []
    private var lastY = 0

    init(input: URL, original: URL) {
        self.input = input
        self.original = original
    }

    mutating func parse(_ data: Data) -> [SyncSpot] {
        guard data.starts(with: "SyncTeX Version:1".utf8) else { return [] }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [SyncSpot] in
            let chars = bytes.bindMemory(to: UInt8.self)
            var start = 0
            while start < chars.count {
                var end = start
                while end < chars.count && chars[end] != 10 { end += 1 }
                guard end - start < 65_536, boxes.count < 1024,
                      spots.count < 500_000, !Task.isCancelled else { return [] }
                if end > start { consume(chars[start..<end]) }
                start = end + 1
            }
            // A template can collect an input now and typeset it later under
            // another tag (for example, an abstract in the title macro).
            if sawPage { inputFiles = sources.keys.sorted().compactMap { sources[$0]?.file } }
            return spots
        }
    }

    private mutating func consume(_ bytes: SyncBytes) {
        guard let code = bytes.first else { return }
        if code == 73 || (page < 0 && (65...90).contains(code)) {
            header(String(decoding: bytes, as: UTF8.self)); return
        }
        var reader = SyncNumberReader(bytes: bytes)
        if code == 123 { // {sheet
            let sheet = reader.number() ?? 0
            page = sheet > 0 ? sheet - 1 : -1
            if page >= 0 { sawPage = true }
            boxes.removeAll(keepingCapacity: true)
            return
        }
        guard page >= 0 else { return }
        switch code {
        case 125: page = -1; boxes.removeAll(keepingCapacity: true)
        case 41: // end horizontal box
            if let box = boxes.popLast() { box.emit(page: page, sources: sources, into: &spots) }
        case 40, 104, 103, 107, 120, 36, 114: // (, h, g, k, x, $, r
            guard let record = reader.record(lastY: lastY) else {
                if code == 40 { boxes.append(SyncBox()) }
                return
            }
            lastY = record.y
            let x = Double(record.x + xOffset) * scale
            let y = Double(record.y + yOffset) * scale
            let width = Double(record.width) * scale
            if code == 40 {
                let rect = CGRect(x: x, y: y - Double(record.height) * scale, width: width,
                                  height: Double(record.height + record.depth) * scale)
                boxes.append(SyncBox(key: record.key, rect: rect))
            } else if !boxes.isEmpty && code != 114 {
                boxes[boxes.count - 1].mark(code: code, at: x, width: width, key: record.key)
            }
        default: break
        }
    }

    private mutating func header(_ line: String) {
        let fields = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count >= 2 else { return }
        if fields[0] == "Input", fields.count == 3, let key = Int(fields[1]), key > 0, sources.count < 2048 {
            let path = String(fields[2]).trimmingCharacters(in: .newlines)
            sources[key] = SyncSource(path: path, input: input, original: original)
            return
        }
        guard let n = Int32(fields[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        switch fields[0] {
        case "Magnification" where n > 0: magnification = Int(n)
        case "Unit" where n > 0: unit = Int(n)
        case "X Offset": xOffset = Int(n)
        case "Y Offset": yOffset = Int(n)
        default: return
        }
        scale = Double(unit) * Double(magnification) / 65_781_760.0
    }
}

private typealias SyncBytes = Slice<UnsafeBufferPointer<UInt8>>

private struct SyncKey: Equatable {
    let tag: Int
    let line: Int
}

private struct SyncRecord {
    let key: SyncKey
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let depth: Int
}

private struct SyncNumberReader {
    let bytes: SyncBytes
    var cursor: Int

    init(bytes: SyncBytes) {
        self.bytes = bytes
        cursor = bytes.startIndex + 1
    }

    mutating func number() -> Int? {
        let minus = take(45)
        let start = cursor
        var value = 0
        while cursor < bytes.endIndex, (48...57).contains(bytes[cursor]) {
            value = value * 10 + Int(bytes[cursor] - 48)
            guard value <= 2_147_483_648 else { return nil }
            cursor += 1
        }
        guard cursor > start else { return nil }
        return minus ? -value : value
    }

    mutating func take(_ byte: UInt8) -> Bool {
        guard cursor < bytes.endIndex, bytes[cursor] == byte else { return false }
        cursor += 1
        return true
    }

    mutating func record(lastY: Int) -> SyncRecord? {
        guard let tag = number(), take(44), let line = number() else { return nil }
        if take(44) { _ = number() } // optional source column
        guard take(58), let x = number(), take(44) else { return nil }
        let y = take(61) ? lastY : number()
        guard let y else { return nil }
        let width = take(58) ? number() : nil
        let height = take(44) ? number() : nil
        let depth = take(44) ? number() : nil
        return SyncRecord(key: SyncKey(tag: tag, line: line), x: x, y: y, width: width ?? 0,
                          height: height ?? 0, depth: depth ?? 0)
    }
}

private struct SyncBox {
    let key: SyncKey?
    let rect: CGRect
    private var stops: [(SyncKey, CGFloat)] = []
    private var end: CGFloat
    private var usable: Bool { rect.width >= 0.5 && rect.height >= 0.5 && rect.height < 95 && rect.width < 4096 }

    init(key: SyncKey? = nil, rect: CGRect = .zero) {
        self.key = key
        self.rect = rect
        end = rect.maxX
    }

    mutating func mark(code: UInt8, at x: CGFloat, width: CGFloat, key: SyncKey) {
        guard usable, x >= rect.minX - 1, x <= rect.maxX + 1 else { return }
        if abs(rect.maxX - x) < 0.2 && (code == 107 || code == 103) {
            if code == 107 && width > 0 { end = max(rect.minX, x - width) }
            return
        }
        let boundary = min(rect.maxX, x + (code == 104 ? width : 0))
        guard boundary >= stops.last?.1 ?? rect.minX else { return }
        if stops.last?.0 == key { stops[stops.count - 1].1 = boundary }
        else { stops.append((key, boundary)) }
    }

    func emit(page: Int, sources: [Int: SyncSource], into result: inout [SyncSpot]) {
        guard usable, end - rect.minX > 0.4 else { return }
        if stops.isEmpty, let key {
            append(key, page, sources, rect.minX, end, &result)
            return
        }
        var left = rect.minX
        for (i, point) in stops.enumerated() {
            let right = i == stops.count - 1 ? end : min(point.1, end)
            append(point.0, page, sources, left, right, &result)
            left = max(left, right)
        }
    }

    private func append(_ key: SyncKey, _ page: Int, _ sources: [Int: SyncSource], _ left: CGFloat,
                        _ right: CGFloat, _ result: inout [SyncSpot]) {
        guard right - left > 0.4, let source = sources[key.tag], let line = source.line(key.line) else { return }
        let geometry = CGRect(x: left, y: rect.minY, width: right - left, height: rect.height)
        result.append(SyncSpot(file: source.file, line: line, page: page, rect: geometry))
    }
}

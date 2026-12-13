import AppKit

extension LiveSlides {
    static func isEdited(_ path: String) async throws -> Bool {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.Powerpoint").isEmpty
        else { throw LiveSlideFailure.closed }
        return try await Slides.scheduled {
            try decodeProbe(Slides.invoke(script, arguments: [path, "check-edits"], timeout: .seconds(5)))
        }
    }

    static func decodeProbe(_ data: Data) throws -> Bool {
        switch String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "dirty": return true
        case "clean": return false
        case "closed": throw LiveSlideFailure.closed
        case "ambiguous": throw LiveSlideFailure.ambiguous
        default: throw LiveSlideFailure.stale
        }
    }
}

struct DeckStamp: Equatable {
    let inode: UInt64?
    let size: UInt64?
    let modified: Date?

    init(_ path: String) {
        let file = path.hasPrefix("file:") ? URL(string: path)?.path : path
        let attributes = file.flatMap { value -> [FileAttributeKey: Any]? in
            guard value.hasPrefix("/") else { return nil }
            return try? FileManager.default.attributesOfItem(atPath: value)
        }
        inode = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        size = (attributes?[.size] as? NSNumber)?.uint64Value
        modified = attributes?[.modificationDate] as? Date
    }
}

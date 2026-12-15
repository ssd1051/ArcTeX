import Foundation

/// A binding observes saves only after it has been enabled. Local documents
/// use the disk revision, so a complete edit/save between two ticks is visible.
@MainActor
final class SavedSlideTracker {
    private var revisions = [String: DeckStamp]()
    private var cloudDirty = Set<String>()
    private var retryAfter = [String: Date]()

    func reconcile(_ links: [FigureLink], enabled: Bool) {
        let paths = enabled ? Set(links.filter { !$0.paused }.map { $0.slide.deckPath }) : []
        revisions = revisions.filter { paths.contains($0.key) }
        cloudDirty.formIntersection(paths)
        retryAfter = retryAfter.filter { paths.contains($0.key) }
        for path in paths where revisions[path] == nil {
            revisions[path] = DeckStamp(path)
        }
    }

    func needsCheck(_ path: String, stamp: DeckStamp, explicit: Bool) -> Bool {
        guard explicit || retryAfter[path, default: .distantPast] <= Date() else { return false }
        guard let old = revisions[path] else { return false }
        if stamp.modified != nil { return old != stamp }
        // Local files can disappear briefly during an atomic save.
        return old.modified == nil && (path.starts(with: "https://") || !path.hasPrefix("/"))
    }

    func ready(_ path: String, stamp: DeckStamp, dirty: Bool) -> Bool {
        if stamp.modified == nil {
            if dirty { cloudDirty.insert(path) }
            return !dirty && cloudDirty.contains(path)
        }
        return !dirty && revisions[path] != stamp && stamp == DeckStamp(path)
    }

    func record(_ path: String, stamp: DeckStamp, success: Bool) {
        if success {
            revisions[path] = stamp
            cloudDirty.remove(path)
            retryAfter.removeValue(forKey:path)
        } else {
            retryAfter[path] = Date().addingTimeInterval(5)
        }
    }
}

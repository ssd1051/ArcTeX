import AppKit
import SwiftUI

@MainActor
final class LinkMonitor: ObservableObject {
    @Published private(set) var links = [FigureLink]() {
        didSet { studio?.editor.linkedFigurePaths = Set(links.map(\.path)) }
    }
    // Only a user-initiated refresh should animate the badge. An idle probe or
    // a scan of unrelated slides must not invalidate the sidebar or PDF layout.
    @Published private(set) var manualRefresh = false
    private var exporting = false
    var syncing: Bool { exporting || checking }
    @Published private var reportedIssues = [String: LinkIssue]()
    var problems: [String: String] { reportedIssues.mapValues(\.message) }
    @Published private(set) var lastSync: Date?
    @Published private(set) var failure: String?

    @Published private(set) var savePresentations = true
    var saveDeck: ([SlideLink]) async throws -> Void = LiveSlides.saveLinked

    func setSavePresentations(_ enabled: Bool) {
        guard enabled != savePresentations else { return }
        savePresentations = enabled
        if enabled { quiet = quiet.filter { !$0.value.hadUnsavedChanges } }
        if studio?.remember == true { AppPreferences.shared.set(!enabled, forKey: "disableLinkedSaving") }
        cancel()
        schedule()
    }

    var isPowerPointActive: () -> Bool = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.microsoft.Powerpoint"
    }
    var fetch: ([SlideLink]) async throws -> [SlideLink: Data] = LiveSlides.export
    private weak var studio: Studio?
    private var store: LinkStore?
    private var originals: SlideOriginals?
    private var temporaryPauses = Set<String>()
    private var tick: Task<Void, Never>?
    private var job: Task<Void, Never>?
    private var nextRun = Date.distantPast
    private var wasEditing = false
    var probe: ((String) async throws -> Bool)?
    var activity: () -> Double = {
        // Use aggregate counters only. No input events, key contents, or
        // pointer coordinates are captured, logged or stored.
        [CGEventType.keyDown, .leftMouseUp, .rightMouseUp, .otherMouseUp].reduce(0.0) {
            $0 + Double(CGEventSource.counterForEventType(.combinedSessionState, eventType: $1))
        }
    }
    private var quiet = [String: Observation]()
    private var checking = false
    private var lastActivity = 0.0
    private struct Observation {
        let stamp: DeckStamp
        let edits: Double
        let paths: Set<String>
        let hadUnsavedChanges: Bool
    }
    private var session = UUID()

    func configure(for studio: Studio) {
        stop()
        self.studio = studio
        probe = studio.remember ? LiveSlides.isEdited : nil
        savePresentations = studio.remember && !AppPreferences.shared.bool(forKey: "disableLinkedSaving")
        let local = studio.remember ? nil : studio.root.appendingPathComponent(".folio-test-links")
        let storage = LinkStore(root: studio.root, storage: local)
        do {
            let saved = try storage.load()
            self.store = storage
            let cache = studio.remember ? nil : studio.root.appendingPathComponent(".folio-test-originals")
            originals = SlideOriginals(root: studio.root, storage: cache)
            if studio.editOnly { temporaryPauses = Set(saved.filter { !$0.paused }.map(\.path)) }
            links = studio.editOnly ? saved.map { $0.pausing(true) } : saved
            schedule()
        } catch { failure = error.localizedDescription }
    }

    func stop() {
        cancel()
        quiet = [:]
        temporaryPauses = []
        links = []
        studio = nil
        store = nil
        originals = nil
        reportedIssues = [:]
        lastSync = nil
        failure = nil
    }

    private func cancel() {
        session = UUID()
        tick?.cancel()
        job?.cancel()
        checking = false
        exporting = false
        if manualRefresh { manualRefresh = false }
    }

    func add(path: String, slide: SlideLink, bytes: Data, replacing oldPath: String?) throws {
        guard let store, let studio else { throw UserIssue(L("Open a project first.", "请先打开项目。")) }
        let link = try store.makeLink(path: path, source: studio.file, slide: slide, data: bytes)
        guard store.isReferenced(link) else { throw UserIssue(L("The figure reference changed. Select the figure again.",
                                                                "图片引用已变化，请重新选择。")) }
        let remaining = links.filter { $0.path != oldPath || store.isReferenced($0) }
        try persist(remaining + [link])
        lastSync = Date()
    }

    func requireStorage() throws {
        guard let store else { throw UserIssue(failure ?? L("Open a project first.", "请先打开项目。")) }
        _ = try store.load()
    }

    // Reserve provenance before touching the source. All three steps run on the main actor
    // without suspension, so automatic refresh cannot race the source edit.
    func insertLinked(path: String, slide: SlideLink, bytes: Data, crop: SlideCrop?, at target: EditTarget,
                      apply: () throws -> Void) throws {
        guard let store else { throw UserIssue(failure ?? L("Couldn’t find the current project.", "找不到当前项目。")) }
        let link = try store.makeLink(path: path, source: target.file, slide: slide, data: bytes, crop: crop)
        let previous = links
        try persist(previous + [link])
        do {
            try apply()
        } catch {
            if !store.isReferenced(link) {
                do { try persist(previous) }
                catch {
                    failure = L("Couldn’t insert the figure or restore the previous link. \(error.localizedDescription)",
                                "插图失败，未能恢复原链接记录。\(error.localizedDescription)")
                }
            }
            throw error
        }
        retireReplacedFigure(target)
        lastSync = Date()
    }

    func retireReplacedFigure(_ target: EditTarget) {
        guard let store, let old = FigureEdit.imagePath(in: target.original, selection: target.range),
              let link = links.first(where: { $0.path == old }), !store.isReferenced(link) else { return }
        // Retain provenance in the sidebar even when the last reference is replaced.
        do { try persist(links.map { $0.id == old ? $0.pausing(true) : $0 }) }
        catch { failure = error.localizedDescription }
    }

    private func referencedLink(_ link: FigureLink) throws -> FigureLink {
        guard let studio, let store else { throw UserIssue(L("Open a project first.", "请先打开项目。")) }
        if store.isReferenced(link) { return link }
        // Editing a moved command is an explicit instruction to follow it. Never
        // scan unrelated files or adopt a manually modified PDF.
        guard FigureEdit.referencedPaths(in: studio.text).contains(link.path) else {
            throw UserIssue(L("The original file no longer references this figure. Click Edit in the file that now uses it to resume syncing.",
                              "原文稿已不再引用这张图，请在引用它的源文件中点「编辑」恢复同步。"))
        }
        let moved = try store.makeLink(path: link.path, source: studio.file, slide: link.slide,
                                       data: store.currentData(link), crop: link.crop)
        guard store.isReferenced(moved) else { throw UserIssue(L("The figure reference changed. Select the figure again.",
                                                                 "图片引用已变化，请重新选择。")) }
        return moved
    }

    func resumeEditing(_ requested: FigureLink) throws {
        guard let link = links.first(where: { $0.path == requested.path && $0.slide == requested.slide }) else {
            throw UserIssue(L("The link changed. Select the figure again.", "链接已改变，请重新选择图片。"))
        }
        let resumed = try referencedLink(link).pausing(false)
        if link != resumed { try persist(links.map { $0.id == link.id ? resumed : $0 }) }
        if link != resumed || reportedIssues[link.path] != nil { quiet[link.slide.deckPath] = nil }
        nextRun = .distantPast
        guard !syncing, studio?.dirty == false else { return }
        let path = link.slide.deckPath
        if probe == nil {
            let group = links.filter { !$0.paused && $0.slide.deckPath == path }
            startRefresh(group, edits: activity(), dirty: [:])
            return
        }
        // Reopening a known slide requires an edit-state check, not a forced
        // export. Keep the last verified file stamp, including on a second Edit.
        let token = session
        checking = true
        job = Task { [weak self] in
            guard let self, self.session == token, !Task.isCancelled else { return }
            self.checking = false
            await self.checkChanges(inspecting: path)
        }
    }

    func relink(_ link: FigureLink, to slide: SlideLink, bytes: Data, crop: SlideCrop? = nil) throws {
        try replaceFigure(link, slide: slide, paused: false, bytes: bytes, crop: crop)
    }

    func recrop(_ link: FigureLink, bytes: Data, crop: SlideCrop) throws {
        try replaceFigure(link, slide: link.slide, paused: link.paused, bytes: bytes, crop: crop)
    }

    private func replaceFigure(_ link: FigureLink, slide: SlideLink, paused: Bool, bytes: Data,
                               crop: SlideCrop?) throws {
        guard let studio, let store, links.contains(link) else {
            throw UserIssue(L("The original link changed. Select the figure again.", "原链接已改变，请重新选择。"))
        }
        try studio.flush()
        let reference = try referencedLink(link)
        let original = try store.currentData(link)
        let updated = try store.update(link, data: bytes)
        let next = FigureLink(path: link.path, source: reference.source, slide: slide,
                              paused: paused, checksum: updated.checksum, crop: crop)
        do {
            try persist(links.map { $0.id == link.id ? next : $0 })
        } catch {
            do { _ = try store.update(updated, data: original) }
            catch {
                throw UserIssue(L("Couldn’t save the link or restore the original figure. Check write access to the figures folder.",
                                  "无法保存新链接，原图恢复失败。请检查 figures 目录和写入权限。"))
            }
            throw error
        }
        quiet[link.slide.deckPath] = nil
        quiet[slide.deckPath] = nil
        reportedIssues[link.path] = nil
        lastSync = Date()
        studio.previewStale = true
        if studio.autoCompile { studio.compile() }
    }

    func originalPage(for link: FigureLink) async throws -> Data {
        guard let store, let originals, links.contains(link) else { throw UserIssue(L("The link changed. Select the figure again.", "链接已改变，请重新选择。")) }
        let local = try await Task.detached(priority: .userInitiated) {
            let current = try store.currentData(link)
            return (link.crop ?? .full) == .full ? current : try originals.read(link)
        }.value
        if let local { return local }
        try Task.checkCancellation()
        do {
            guard let page = try await fetch([link.slide])[link.slide] else { throw LiveSlideFailure.deleted }
            return page
        } catch LiveSlideFailure.closed {
            guard let load = studio?.services.loadDeck,
                  let url = try await Slides.scheduled({ try DeckBridge.localFile(link.slide.deckPath) }) else {
                throw DeckBridgeError.missingFile
            }
            let snapshot = try await load(url)
            guard let index = snapshot.slides.firstIndex(where: { $0.slideID == link.slide.slideID }) else {
                throw LiveSlideFailure.deleted
            }
            return try await Task.detached { try Slides.extract(snapshot.pdf, page: index + 1) }.value
        }
    }

    func rememberPage(_ page: Data, for link: FigureLink) {
        guard let originals else { return }
        do {
            if (link.crop ?? .full) != .full { try originals.save(page, for: link) }
            else { try originals.remove(link) }
        } catch {
            failure = L("Couldn’t cache the original slide. You may need PowerPoint to adjust the crop. \(error.localizedDescription)",
                        "原页缓存不可用。下次调整裁切时可能需要打开 PowerPoint。\(error.localizedDescription)")
        }
    }

    func adjustProjectLinks(_ item: ProjectItem, root: URL, destination: URL?) throws -> [FigureLink] {
        guard !links.isEmpty, let old = SidebarPath.relative(item.url, to: root) else { return [] }
        let new = destination.flatMap { SidebarPath.relative($0, to:root) }
        func matches(_ path: String) -> Bool { path == old || item.folder && path.hasPrefix(old + "/") }
        let next = links.compactMap { link -> FigureLink? in
            if matches(link.path) { return nil }
            guard matches(link.source) else { return link }
            guard let new else { return nil }
            let source = new + link.source.dropFirst(old.count)
            guard ["tex","ltx"].contains((source as NSString).pathExtension.lowercased()) else { return nil }
            return FigureLink(path:link.path,source:source,slide:link.slide,paused:link.paused,
                              checksum:link.checksum,crop:link.crop)
        }
        let detached = links.filter { !Set(next.map(\.path)).contains($0.path) }
        if next != links { try persist(next) }
        return detached
    }

    func restoreProjectLinks(_ detached: [FigureLink]) throws {
        guard let store, !detached.isEmpty else { return }
        let available = detached.filter { link in
            !links.contains { $0.path == link.path } && store.isReferenced(link) && (try? store.currentData(link)) != nil
        }
        if !available.isEmpty { try persist(links + available) }
    }

    func toggle(_ link: FigureLink) {
        guard links.contains(link) else { return }
        do {
            try persist(links.map { $0.id == link.id ? $0.pausing(!link.paused) : $0 })
            if link.paused { refreshNow() }
        } catch { failure = error.localizedDescription }
    }

    func remove(_ link: FigureLink) {
        do {
            try persist(links.filter { $0.id != link.id })
            try originals?.remove(link)
        }
        catch { failure = error.localizedDescription }
    }

    private func persist(_ next: [FigureLink]) throws {
        guard let store else { throw UserIssue(L("Couldn’t find the current project.", "找不到当前项目。")) }
        try saveRecords(next, store: store)
        cancel()
        links = next
        let enabled = Set(next.filter { !$0.paused }.map(\.path))
        reportedIssues = reportedIssues.filter { enabled.contains($0.key) }
        failure = nil
        schedule()
    }

    private func saveRecords(_ next: [FigureLink], store: LinkStore) throws {
        let stillTemporary = temporaryPauses.intersection(next.filter(\.paused).map(\.path))
        try store.save(next.map { stillTemporary.contains($0.path) ? $0.pausing(false) : $0 })
        temporaryPauses = stillTemporary
    }

    private func schedule() {
        guard studio?.remember == true else { return }
        beginAutomaticUpdates()
    }

    func beginAutomaticUpdates() {
        tick?.cancel()
        guard links.contains(where: { !$0.paused }) else { return }
        nextRun = Date().addingTimeInterval(2)
        wasEditing = false
        tick = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                await self.checkForeground()
            }
        }
    }

    private func checkForeground() async {
        guard !syncing, let studio, !studio.importing, !studio.dirty,
              studio.deckRequest == nil, studio.openingFigure == nil else { return }
        let editing = isPowerPointActive()
        let returned = wasEditing && !editing
        if editing && !wasEditing { nextRun = .distantPast }
        wasEditing = editing
        guard returned || Date() >= nextRun else { return }
        nextRun = Date().addingTimeInterval(editing ? 2 : 20)
        if editing || returned { lastActivity = activity() }
        await checkChanges(input: lastActivity)
    }

    func checkChanges(input: Double? = nil, inspecting focus: String? = nil) async {
        guard !syncing, let studio, !studio.dirty else { return }
        guard let probe else {
            let active = links.filter { !$0.paused }
            guard !active.isEmpty else { return }
            startRefresh(active, edits: input ?? activity(), dirty: [:])
            await job?.value
            return
        }
        let id = session
        checking = true
        defer { if session == id { checking = false } }
        let edits = input ?? activity()
        let active = links.filter { !$0.paused }
        var pending = [FigureLink]()
        var state = [String: Bool]()
        var observed = [String: DeckStamp]()
        for (path, group) in Dictionary(grouping: active, by: { $0.slide.deckPath }) {
            if let focus, path != focus { continue }
            let previous = quiet[path]
            let stamp = DeckStamp(path)
            let paths = Set(group.map(\.path))
            let revised = previous?.stamp != stamp || previous?.paths != paths
            guard focus != nil || revised || previous?.edits != edits else { continue }
            do {
                let dirty = try await probe(path)
                guard session == id, !Task.isCancelled else { return }
                if revised || dirty || previous?.hadUnsavedChanges == true {
                    pending += group
                    state[path] = dirty
                    observed[path] = stamp
                } else {
                    quiet[path] = Observation(stamp: stamp, edits: edits, paths: paths, hadUnsavedChanges: false)
                    for link in group where reportedIssues[link.path] == .slide(.closed) {
                        reportedIssues[link.path] = nil
                    }
                }
            } catch {
                guard session == id, !Task.isCancelled else { return }
                // Retain one visible error, and check the document again when
                // it returns. Do not notify SwiftUI repeatedly for the same error.
                quiet[path] = nil
                let message = LinkIssue(error)
                for link in group where reportedIssues[link.path] != message {
                    reportedIssues[link.path] = message
                }
            }
        }
        guard session == id, !pending.isEmpty, !studio.dirty, !Task.isCancelled else { return }
        startRefresh(pending, edits: edits, dirty: state, observed: observed)
        await job?.value
    }

    func refreshNow() {
        guard !syncing, let studio, !studio.dirty else { return }
        let enabled = links.filter { !$0.paused }
        guard !enabled.isEmpty else { return }
        startRefresh(enabled, edits: activity(), dirty: [:], manual: true)
    }

    private func startRefresh(_ enabled: [FigureLink], edits: Double, dirty: [String: Bool],
                              observed: [String: DeckStamp] = [:], manual: Bool = false) {
        guard let store else { return }
        let id = session
        let beganAt = activity()
        let run = fetch
        let cache = originals
        let saver = savePresentations ? saveDeck : nil
        let decks = Dictionary(grouping: enabled, by: { $0.slide.deckPath })
        let savePaths = Set(decks.keys.filter { manual || dirty[$0] != false })
        let stamps = observed.isEmpty ? Dictionary(uniqueKeysWithValues: decks.keys.map { ($0, DeckStamp($0)) }) : observed
        exporting = true
        if manual { manualRefresh = true }
        job = Task { [weak self] in
            let start = Date()
            let result = await LinkCycle.collect(enabled, store: store, cache: cache, save: saver, savePaths: savePaths, fetch: run)
            guard let self, self.session == id, !Task.isCancelled else { return }
            if self.studio?.dirty == false, self.studio?.deckRequest == nil {
                self.finish(result, store: store, pending: enabled, manual: manual)
                for (path, group) in decks {
                    // A stale LaTeX reference is a per-figure issue, never an
                    // unsaved change in the PowerPoint presentation.
                    let success = group.allSatisfy { result.inactive.contains($0.path) || self.reportedIssues[$0.path] == nil }
                    let autoSaved = saver != nil && savePaths.contains(path)
                    if success && autoSaved && self.activity() != beganAt {
                        // PowerPoint may have saved a newer change than the PDF just exported.
                        self.quiet[path] = nil
                        continue
                    }
                    // With no save of our own, the export only verifies the original
                    // stamp. A manual save during the export needs another check.
                    let stamp = autoSaved || !success ? DeckStamp(path) : stamps[path] ?? DeckStamp(path)
                    self.quiet[path] = Observation(stamp: stamp, edits: edits,
                        paths: Set(group.map(\.path)), hadUnsavedChanges: !success || (dirty[path] == true && saver == nil))
                }
            }
            self.exporting = false
            if manual { self.manualRefresh = false }
            let base = self.wasEditing ? (result.completed ? 2.0 : 12.0) : 20.0
            let delay = max(base, min(60, -start.timeIntervalSinceNow * 1.5))
            self.nextRun = Date().addingTimeInterval(delay)
        }
    }

    private func finish(_ changes: LinkCycle, store: LinkStore, pending: [FigureLink], manual: Bool) {
        guard let studio, !studio.dirty else { return }
        var issues = changes.errors
        let previous = links
        let next = links.map { link -> FigureLink in
            guard changes.changed[link.path] != nil || changes.originals[link.path] != nil,
                  store.isReferenced(link) else { return link }
            do {
                let updated = try changes.changed[link.path].map { try store.update(link, data: $0) } ?? link
                // The display can be unchanged even when newly drawn content lies outside the crop.
                // A PowerPoint save error is independent of the exported page and its cache.
                if let page = changes.originals[link.path] { rememberPage(page, for: updated) }
                return updated
            } catch { issues[link.path] = LinkIssue(error); return link }
        }
        let checked = Set(pending.map(\.path))
        let updatedIssues = reportedIssues.filter { !checked.contains($0.key) }.merging(issues) { _, new in new }
        if updatedIssues != reportedIssues { reportedIssues = updatedIssues }
        if changes.completed && (manual || next != previous) { lastSync = Date() }
        guard next != previous else { return }
        links = next
        do { try saveRecords(next, store: store); failure = nil }
        catch { failure = error.localizedDescription }
        studio.previewStale = true
        if studio.autoCompile { studio.compile() }
    }
}

private struct LinkCycle {
    var changed = [String: Data]()
    var inactive = Set<String>()
    var originals = [String: Data]()
    var errors = [String: LinkIssue]()
    var completed = false

    static func collect(_ links: [FigureLink], store: LinkStore, cache: SlideOriginals?,
                        save: (([SlideLink]) async throws -> Void)?, savePaths: Set<String>,
                        fetch: ([SlideLink]) async throws -> [SlideLink: Data]) async -> LinkCycle {
        var result = LinkCycle()
        let active = links.filter { link in
            guard store.isReferenced(link) else {
                result.inactive.insert(link.path)
                result.errors[link.path] = .unreferenced
                return false
            }
            return true
        }
        for group in Dictionary(grouping: active, by: { $0.slide.deckPath }).values {
            if Task.isCancelled { break }
            let slides = Array(Set(group.map(\.slide)))
            do {
                let pages = try await retryWhileBusy { try await fetch(slides) }
                for item in group {
                    if Task.isCancelled { break }
                    do {
                        guard let page = pages[item.slide] else { throw LiveSlideFailure.deleted }
                        let original = try store.currentData(item)
                        let data: Data
                        let cropped = (item.crop ?? .full) != .full
                        if let crop = item.crop, cropped {
                            if let prior = try cache?.read(item), prior == page {
                                result.completed = true
                                continue
                            }
                            data = try SlideCropEngine.apply(crop, to: page)
                        } else { data = page }
                        if original != data, try PageFingerprint.digest(original) != PageFingerprint.digest(data) {
                            result.changed[item.path] = data
                        }
                        if cropped { result.originals[item.path] = page }
                        result.completed = true
                    } catch { result.errors[item.path] = LinkIssue(error) }
                }
            } catch {
                for link in group { result.errors[link.path] = LinkIssue(error) }
            }
            // Export from the in-memory slide first. PowerPoint can briefly
            // remove a presentation from its collection during an in-place save.
            if let save, let path = slides.first?.deckPath, savePaths.contains(path), !Task.isCancelled {
                do { try await retryWhileBusy { try await save(slides) } }
                catch {
                    for item in group {
                        result.errors[item.path] = .autosave(LinkIssue(error))
                    }
                }
            }
        }
        return result
    }

    private static func retryWhileBusy<T>(_ work: () async throws -> T) async throws -> T {
        for delay in [300, 650] {
            try Task.checkCancellation()
            do { return try await work() }
            catch LiveSlideFailure.closed, LiveSlideFailure.stale, SlideFailure.stale {
                try await Task.sleep(for: .milliseconds(delay))
            }
        }
        try Task.checkCancellation()
        return try await work()
    }
}

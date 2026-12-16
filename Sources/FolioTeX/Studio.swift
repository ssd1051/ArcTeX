import AppKit
import SwiftUI
import PDFKit

struct EditTarget {
    let file: URL
    let original: String
    let range: NSRange
    var selected: String { Range(range, in: original).map { String(original[$0]) } ?? "" }
}

@MainActor
final class Studio: ObservableObject {
    var onSelectLanguage: ((InterfaceLanguage) -> Void)?
    @Published var main = URL(fileURLWithPath: "/")
    @Published var file = URL(fileURLWithPath: "/")
    @Published var items = [ProjectItem]()
    @Published var headings = [Heading]()
    @Published var text = ""
    @Published var selection = NSRange(location: 0, length: 0)
    @Published var dirty = false
    @Published var autoCompile = true
    private(set) var editOnly = false
    @Published var preferFastBuild = true
    @Published var usedFastBuild = false
    @Published var liveParagraphs = true
    @Published var localPreview: LocalPreview?
    @Published var cachedImageCount = 0
    var navigationJob: Task<Void, Never>?
    var compiledSources: [String:String] = [:]
    var syncIndex: SyncIndex?
    var auxiliary: Data?
    var header = ""
    var previousDuration: Double = 0
    var localJob: Task<Void, Never>?
    var localID = UUID()
    @Published var compiling = false
    @Published var previewStale = true
    @Published var previousPreview = false
    private var previewLoader: Task<Void, Never>?
    @Published var buildError = false
    @Published var log = ""
    @Published var elapsed = ""
    @Published var showLog = false
    @Published var diagnostics: [TeXDiagnostic] = []
    @Published var diagnosticHistory: [DiagnosticBatch] = []
    @Published var focusedDiagnostic: String?
    @Published var analyzingID: String?
    @Published var diagnosticContexts = [String: DiagnosticContext]()
    @Published var diagnosticHints = [String: DiagnosticHint]()
    @Published var diagnosticErrors = [String: String]()
    @Published var autoDiagnose = false
    @Published var showAISettings = false
    let connections: AIConnections
    var diagnosticDate = Date()
    var diagnosticRevision: UUID?
    var openedForError = false
    var authorizedDiagnosisScope: String?
    var autoRequestKey: String?
    var diagnosisID = UUID()
    var diagnosisJob: Task<Void,Never>?
    var repairJob: Task<Void,Never>?
    @Published var assetPreview: AssetPreview?
    let assetBridge = PreviewBridge()
    var assetJob: Task<Void,Never>?
    @Published var pdf: PDFDocument?
    @Published var showCloud = false
    let cloud = CloudSession()
    @Published var showSidebar = true
    @Published var showPDF = true
    @Published var showAI = false
    @Published var showSlides = false
    @Published var showLinkPicker = false
    @Published var linkSelection = -1
    @Published var linkImages: [(path: String, range: NSRange)] = []
    var linking = false
    let monitor = LinkMonitor()
    @Published var importing = false
    @Published var deckRequest: DeckRequest?
    @Published var deckSnapshot: DeckSnapshot?
    @Published var deckError: String?
    @Published var cropDraft: SlideCropDraft?
    @Published var savingCrop = false
    @Published var openingFigure: String?
    @Published var missingFigure: MissingFigure?
    var deckJob: Task<Void, Never>?
    var deckToken = UUID()
    @Published var slides = [SlideWindow]()
    @Published var slidesError: String?
    @Published var slideQuerying = false
    @Published var notice: String?
    @Published var problem: String?
    @Published var saveError: String?
    @Published var previewFile: URL?
    @Published var previewWriteError: String?
    @Published var font: CGFloat = 14
    @Published var provider: AIProvider = .codex {
        didSet { if provider != oldValue { changeProvider() } }
    }
    @Published var prompt = ""
    @Published var suggestion = ""
    @Published var aiError: String?
    @Published var generating = false
    @Published var draft: EditTarget?
    @Published var collapsed = Set<URL>()
    @Published var lastRemoval: ProjectTrashRecord?

    var services = EditorServices()
    let editor = EditorBridge()
    let preview = PreviewBridge()
    let remember: Bool
    var root: URL { main.deletingLastPathComponent() }
    var target: EditTarget { EditTarget(file: file, original: text, range: selection) }
    var baseline = ""
    var buildJob: Task<Void, Never>?
    var changeJob: Task<Void, Never>?
    private var checkpointJob: Task<Void, Never>?
    var noticeJob: Task<Void, Never>?
    var aiJob: Task<Void, Never>?
    var slideJob: Task<Void, Never>?
    var slideTarget: EditTarget?
    var revision = UUID()
    var aiID = UUID()
    var data: Data?

    init(remember: Bool = true) {
        self.remember = remember
        connections = AIConnections(preferences: remember ? .shared : nil)
        if remember {
            preferFastBuild = !AppPreferences.shared.bool(forKey: "preferFullBuild")
            liveParagraphs = !AppPreferences.shared.bool(forKey: "disableLocalProof")
        }
        connectNavigation()
        connectFigures()
        if remember, let value = AppPreferences.shared.string(forKey: "provider"),
           let provider = AIProvider(rawValue: value) { self.provider = provider }
    }

    func bootstrap() {
        do {
            if let last = AppPreferences.shared.string(forKey: "mainFile"),
               FileManager.default.fileExists(atPath: last) {
                do {
                    let prefs = AppPreferences.shared
                    let manual = prefs.bool(forKey: "manualOnly")
                    let restricted = (prefs.object(forKey: "editOnly") as? Bool) ?? manual
                    try openMain(URL(fileURLWithPath: last), live: !manual, editOnly: restricted)
                    return
                }
                catch { problem = error.localizedDescription }
            }
            let fm = FileManager.default
            let base = Portable.support.appendingPathComponent("Examples", isDirectory: true)
            try Portable.requireLocal(base)
            try fm.createDirectory(at: base, withIntermediateDirectories: true)
            let example = base.appendingPathComponent("The Geometry of Light")
            guard let source = Bundle.main.resourceURL?.appendingPathComponent("Example") else {
                throw UserIssue(L("The sample project is missing.", "找不到示例文件。"))
            }
            if !fm.fileExists(atPath: example.path) { try fm.copyItem(at: source, to: example) }
            try open(example)
        } catch { problem = error.localizedDescription }
    }

    func open(_ url: URL) throws {
        try flush()
        let requested = url.standardizedFileURL
        let entry = try Workspace.entry(for: requested).standardizedFileURL
        try openMain(entry, active: requested)
    }

    func openMain(_ entry: URL, active: URL? = nil, live: Bool = true, editOnly restrict: Bool? = nil) throws {
        try flush()
        try Portable.requireLocal(entry)
        let requested = active ?? entry
        try Portable.requireLocal(requested)
        let active = requested.hasDirectoryPath || !Workspace.editable.contains(requested.pathExtension.lowercased()) ? entry : requested
        let content = try Workspace.read(active)
        let files = try Workspace.tree(entry.deletingLastPathComponent(), depth: 0, expanded: [])
        stop()
        lastRemoval = nil
        main = entry
        compiledSources = [:]
        syncIndex = nil
        auxiliary = nil
        cachedImageCount = 0
        previousDuration = 0
        header = ""
        items = files
        collapsed = Set(files.filter(\.folder).map(\.url))
        previewStale = true
        previewFile = nil
        previewWriteError = nil
        pdf = nil
        data = nil
        log = ""
        elapsed = ""
        showLog = false
        buildError = false
        load(active, content)
        editOnly = restrict ?? !live
        autoCompile = live
        monitor.configure(for: self)
        configureDiagnostics()
        if remember {
            AppPreferences.shared.set(entry.path, forKey: "mainFile")
            AppPreferences.shared.set(!live, forKey: "manualOnly")
            AppPreferences.shared.set(editOnly, forKey: "editOnly")
        }
        if live {
            displayLastPreview(for:entry)
            compile()
        }
    }

    private func displayLastPreview(for entry: URL) {
        let storage = remember ? nil : root.appendingPathComponent(".folio-test-outputs")
        let store = PreviewStore(main: entry, storage: storage)
        previewLoader = Task { [weak self] in
            let last = await Task.detached(priority: .userInitiated) { store.lastPreview() }.value
            guard let self, !Task.isCancelled, self.main == entry, self.pdf == nil, self.previewStale,
                  let last, let document = PDFDocument(data:last.data), document.pageCount > 0 else { return }
            self.previewFile = last.url
            self.previousPreview = true
            self.data = last.data
            self.pdf = document
        }
    }

    func select(_ url: URL) throws {
        guard url != file else { return }
        try flush()
        let content = try Workspace.read(url)
        load(url, content)
        // Preserve current diagnostics when navigating a failed build. If a
        // source edit invalidated that failure, load() cancelled its debounce.
        if previewStale && autoCompile && !compiling && (!buildError || diagnosticRevision != revision) { compile() }
    }

    func load(_ url: URL, _ content: String) {
        clearLocalPreview()
        navigationJob?.cancel()
        resetAI()
        showAI = false
        prompt = ""
        slideJob?.cancel()
        cancelDeck()
        missingFigure = nil
        slideQuerying = false
        importing = false
        slides = []
        slideTarget = nil
        linking = false
        showLinkPicker = false
        linkImages = []
        linkSelection = -1
        showSlides = false
        changeJob?.cancel()
        cancelCheckpoint()
        saveError = nil
        dirty = false
        file = url
        baseline = content
        text = content
        refreshErrorMarks()
        headings = Workspace.outline(content)
        selection = NSRange(location: 0, length: 0)
    }

    func reload() throws {
        let fresh = try Workspace.read(file)
        beginSourceChange()
        load(file, fresh)
        previewStale = true
        if autoCompile { compile() }
    }

    func refresh() {
        refreshAssetPreview()
        do {
            let expanded = Set(items.filter { $0.folder && !collapsed.contains($0.url) }.map(\.url))
            items = try Workspace.tree(root, expanded: expanded)
            collapsed = Set(items.filter { $0.folder && !expanded.contains($0.url) }.map(\.url))
        } catch { problem = error.localizedDescription }
    }

    func toggleFolder(_ url: URL) {
        if collapsed.contains(url) { collapsed.remove(url) } else { collapsed.insert(url) }
        refresh()
    }

    func edit(_ value: String) {
        guard !text.utf8.elementsEqual(value.utf8) else { return }
        previewStale = true
        beginSourceChange()
        scheduleLocalEdit(after: value)
        text = value
        dirty = !value.utf8.elementsEqual(baseline.utf8)
        if dirty {
            scheduleCheckpoint()
        } else {
            cancelCheckpoint()
            saveError = nil
        }
        changeJob?.cancel()
        revision = UUID()
        buildJob?.cancel()
        compiling = false
        changeJob = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(StudioDelay.delay(localVisible: false)))
                guard let self else { return }
                self.headings = Workspace.outline(self.text)
                try self.flush()
                // Keep the CPU free for a pending short proof. Don't postpone a
                // full build if this edit never qualified for one.
                if self.localJob != nil, self.previousDuration < 0.8 {
                    try await Task.sleep(for: .milliseconds(110))
                }
                if self.localPreview != nil, self.previousDuration < 0.8 {
                    try await Task.sleep(for: .milliseconds(StudioDelay.delay(localVisible: true)))
                }
                if self.autoCompile { self.compile() }
            } catch is CancellationError { return }
            catch { self?.saveError = error.localizedDescription }
        }
    }

    // The idle debounce restarts on every edit. This deadline persists across
    // continuous typing, saving only committed text without triggering a build.
    private func scheduleCheckpoint() {
        guard checkpointJob == nil else { return }
        checkpointJob = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.autosave()
        }
    }

    private func cancelCheckpoint() {
        checkpointJob?.cancel()
        checkpointJob = nil
    }

    func autosave() {
        do { try flush() }
        catch {
            // flush keeps the local draft dirty and exposes the conflict inline.
            return
        }
    }

    func flush() throws {
        cancelCheckpoint()
        guard dirty else { return }
        do {
            try Workspace.save(text, to: file, baseline: baseline)
            baseline = text
            dirty = false
            saveError = nil
        } catch {
            saveError = error.localizedDescription
            throw error
        }
    }

    func compile(full: Bool = false) {
        if full { clearLocalPreview() }
        guard main.pathExtension.lowercased() == "tex" else { return }
        changeJob?.cancel()
        headings = Workspace.outline(text)
        do { try flush() } catch {
            cancelDiagnosis()
            buildJob?.cancel()
            revision = UUID()
            compiling = false
            let diagnostic = TeXDiagnostic(severity:.error, file:file, message:error.localizedDescription,
                title: L("Couldn’t save the file. Build skipped.", "保存未完成，本次没有编译"),
                advice: L("Resolve the save conflict above the editor, then compile again.", "请先处理编辑器上方的保存冲突，再重新编译。"))
            publishDiagnostics([diagnostic],log:error.localizedDescription,failed:true)
            return
        }
        cancelDiagnosis()
        buildJob?.cancel()
        let token = UUID()
        revision = token
        let url = main
        let accelerate = preferFastBuild && !full
        let cache = remember ? nil : root.appendingPathComponent(".folio-test-refcache")
        compiling = true
        buildJob = Task { [weak self] in
            do {
                let result = try await TeXEngine.compile(main: url, fast: accelerate, cache: cache)
                try Task.checkCancellation()
                let items = await Task.detached(priority:.utility) {
                    TeXDiagnostics.parse(log:result.log, main:url, failed:false)
                }.value
                guard let self, token == self.revision, !Task.isCancelled else { return }
                guard let document = PDFDocument(data: result.pdf), document.pageCount > 0 else {
                    throw UserIssue(L("Could not read the compiled PDF.", "生成的 PDF 无法读取。"))
                }
                let storage = self.remember ? nil : self.root.appendingPathComponent(".folio-test-outputs")
                let write = await PDFWriter.shared.save(result.pdf, main: url, storage: storage)
                guard token == self.revision, !Task.isCancelled else { return }
                switch write {
                case .success(let file):
                    let newFile = file != self.previewFile
                    self.previewFile = file
                    self.previewWriteError = nil
                    if newFile { self.refresh() }
                    else if self.assetPreview?.url == file { self.refreshAssetPreview() }
                case .failure(let error):
                    self.previewWriteError = error.localizedDescription
                }
                self.previousPreview = false
                self.syncIndex = result.sync
                self.rememberCompiledSources(result.sync)
                self.auxiliary = result.auxiliary
                self.cachedImageCount = result.imageCount
                self.previousDuration = result.seconds
                self.header = ((try? Workspace.read(url)) ?? "").components(separatedBy: #"\begin{document}"#).first ?? ""
                self.data = result.pdf
                self.previewStale = false
                self.pdf = document
                self.clearLocalPreview()
                self.usedFastBuild = result.fast
                self.elapsed = String(format: "%.2f s", result.seconds)
                self.publishDiagnostics(items,log:result.log,failed:false)
            } catch {
                guard !Task.isCancelled else { return }
                let message = error.localizedDescription
                let items = await Task.detached(priority:.userInitiated) {
                    TeXDiagnostics.parse(log:message,main:url,failed:true)
                }.value
                guard let self, token == self.revision, !Task.isCancelled else { return }
                self.clearLocalPreview()
                self.publishDiagnostics(items,log:message,failed:true)
            }
        }
    }

    func inform(_ message: String) {
        noticeJob?.cancel()
        withAnimation { notice = message }
        noticeJob = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2.2)) } catch { return }
            withAnimation { self?.notice = nil }
        }
    }

    func attempt(_ work: () throws -> Void) {
        do { try work() } catch { problem = error.localizedDescription }
    }

    func stop() {
        closeAssetPreview()
        resetDiagnostics()
        connections.cancel()
        monitor.stop()
        previewLoader?.cancel()
        previousPreview = false
        clearLocalPreview()
        navigationJob?.cancel()
        cancelCheckpoint()
        changeJob?.cancel()
        buildJob?.cancel()
        slideJob?.cancel()
        cancelDeck()
        missingFigure = nil
        noticeJob?.cancel()
        resetAI()
        importing = false
        compiling = false
        slideQuerying = false
        notice = nil
    }
}


private actor PDFWriter {
    static let shared = PDFWriter()

    func save(_ data: Data, main: URL, storage: URL?) -> Result<URL, Error> {
        Result {
            try Task.checkCancellation()
            return try PreviewStore(main: main, storage: storage).save(data)
        }
    }
}

enum StudioDelay {
    static func delay(localVisible: Bool) -> Int {
        // Give an already visible paragraph a little extra time for continuous typing.
        localVisible ? 190 : 220
    }
}

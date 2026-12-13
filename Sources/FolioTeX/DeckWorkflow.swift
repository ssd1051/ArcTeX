import AppKit
import PDFKit
import UniformTypeIdentifiers

struct DeckRequest: Identifiable {
    enum Destination {
        case insert(EditTarget)
        case relink(FigureLink)
        case adjust(FigureLink)
    }
    enum Input {
        case file(URL)
        case exported(Data, SlideLink?, String)
        case original
    }
    let id = UUID()
    let input: Input
    let root: URL
    let destination: Destination

    var existing: FigureLink? {
        switch destination {
        case .insert: return nil
        case .relink(let link), .adjust(let link): return link
        }
    }

    var title: String {
        switch input {
        case .file(let url): return url.lastPathComponent
        case .exported(_, _, let name): return name
        case .original: return existing?.slide.title ?? "PowerPoint"
        }
    }
}

struct MissingFigure {
    let link: FigureLink
    let message: String
}

extension Studio {
    private static let presentationExtensions = ["pptx", "ppt", "pptm", "ppsx", "pps", "ppsm"]
    private static let imageExtensions = ["pdf", "png", "jpg", "jpeg"]

    func connectFigures() {
        editor.onFileDrop = { [weak self] file, offset in self?.handleFileDrop(file, offset: offset) }
        editor.onCropFigure = { [weak self] path in self?.cropFigure(path: path) }
        editor.onEditFigure = { [weak self] path in self?.editFigure(path: path) }
    }

    var canImport: Bool {
        !importing && !slideQuerying && deckRequest == nil && openingFigure == nil && !showCloud
    }

    func handleFileDrop(_ url: URL, offset: Int) {
        guard canImport else { return }
        guard offset >= 0, offset <= text.utf16.count else {
            problem = L("The drop location changed. Drop the file again.", "拖入位置已失效，请重新选择。")
            return
        }
        importAsset(url, at: EditTarget(file: file, original: text, range: NSRange(location: offset, length: 0)))
    }

    func chooseAsset(relinking link: FigureLink? = nil) {
        guard canImport else { return }
        let edit = target
        let panel = NSOpenPanel()
        panel.directoryURL = root
        panel.canCreateDirectories = false
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let extensions = Self.presentationExtensions + (link == nil ? Self.imageExtensions : [])
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        panel.prompt = link == nil ? L("Choose", "选择") : L("Choose Presentation", "选择演示文稿")
        panel.message = link == nil ? L("Choose a PowerPoint file to preview its slides, or insert a PDF, PNG, or JPEG.",
                                        "选择 PowerPoint 文件并预览各页，或直接插入 PDF、PNG、JPEG。") :
            L("Locate the original presentation or choose a different one. Confirm a slide to update the figure.",
              "选择原演示文稿的新位置，或改用另一份演示文稿。确认选页后会更新原图。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let link { beginDeck(url, destination: .relink(link)) }
        else { importAsset(url, at: edit) }
    }

    private func importAsset(_ url: URL, at edit: EditTarget) {
        guard url.isFileURL, canImport else { return }
        attempt {
            try prepareFigure(at: edit)
            let ext = url.pathExtension.lowercased()
            if Self.presentationExtensions.contains(ext) {
                beginDeck(url, destination: .insert(edit))
            } else if Self.imageExtensions.contains(ext) {
                insertNative(url, at: edit)
            } else {
                throw UserIssue(L("Choose a PowerPoint, PDF, PNG, or JPEG file.", "请选择 PowerPoint、PDF、PNG 或 JPEG 文件。"))
            }
        }
    }

    private func insertNative(_ url: URL, at edit: EditTarget) {
        let project = root
        importing = true
        slideJob = Task { [weak self] in
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try NativeFigure.prepare(url, into: project)
                }.value
                guard let self, !Task.isCancelled, self.root == project else { return }
                self.importing = false
                try self.prepareFigure(at: edit)
                let path = try prepared.commit()
                let patch = try FigureEdit.planNative(in: edit.original, selection: edit.range, path: path)
                try self.applyFigure(patch, path: path, at: edit)
                self.monitor.retireReplacedFigure(edit)
                self.inform(patch.isReplacement ? L("Image replaced", "已替换图片") : L("Image inserted", "已插入图片"))
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.importing = false
                self.problem = error.localizedDescription
            }
        }
    }

    func beginDeck(_ url: URL, destination: DeckRequest.Destination) {
        guard url.isFileURL, canImport else { return }
        if case .relink(let link) = destination, !monitor.links.contains(link) {
            problem = L("The figure link changed. Select the figure again.", "图片的链接已经变化，请重新选择。")
            return
        }
        showSlides = false
        showLinkPicker = false
        deckRequest = DeckRequest(input: .file(url), root: root, destination: destination)
        retryDeck()
    }

    func retryDeck() {
        guard let request = deckRequest else { return }
        deckJob?.cancel()
        deckSnapshot = nil
        deckError = nil
        cropDraft = nil
        savingCrop = false
        let load = services.loadDeck
        deckJob = Task { [weak self] in
            do {
                switch request.input {
                case .file(let file):
                    let snapshot = try await load(file)
                    guard let self, self.accepts(request) else { return }
                    guard !snapshot.slides.isEmpty else { throw SlideFailure.noSlide }
                    self.deckSnapshot = snapshot
                case .exported(let data, let slide, _):
                    try await self?.prepareCrop(data, slide: slide, request: request)
                case .original:
                    guard let link = request.existing, let monitor = self?.monitor else { return }
                    let data = try await monitor.originalPage(for: link)
                    try await self?.prepareCrop(data, slide: link.slide, request: request)
                }
            } catch {
                guard let self, self.accepts(request) else { return }
                self.reportCropError(error, request: request)
            }
        }
    }

    func accepts(_ request: DeckRequest) -> Bool {
        !Task.isCancelled && deckRequest?.id == request.id && request.root == root
    }

    func cancelDeck() {
        deckJob?.cancel()
        deckJob = nil
        deckToken = UUID()
        deckRequest = nil
        cropDraft = nil
        savingCrop = false
        deckSnapshot = nil
        deckError = nil
        openingFigure = nil
    }

    func confirmDeckPage(_ index: Int) {
        guard let request = deckRequest, let snapshot = deckSnapshot,
              snapshot.slides.indices.contains(index), accepts(request) else { return }
        let slide = snapshot.slides[index]
        deckJob?.cancel()
        // Keep the sheet open while extracting a vector page, so cancel discards late work.
        deckSnapshot = nil
        deckError = nil
        deckJob = Task { [weak self] in
            do {
                let page = try await Task.detached(priority: .userInitiated) {
                    try Slides.extract(snapshot.pdf, page: index + 1)
                }.value
                guard let self, self.accepts(request) else { return }
                try await self.prepareCrop(page, slide: slide, request: request)
            } catch {
                guard let self, self.accepts(request) else { return }
                self.deckError = error.localizedDescription
            }
        }
    }

    func editFigure(path: String) {
        guard canImport, let link = monitor.links.first(where: { $0.path == path }) else { return }
        do { try flush() } catch { problem = error.localizedDescription; return }
        let token = UUID()
        deckToken = token
        openingFigure = path
        let focus = services.focusSlide
        deckJob = Task { [weak self] in
            defer { if self?.deckToken == token { self?.openingFigure = nil } }
            do {
                try await focus(link.slide)
                guard let self, self.deckToken == token, !Task.isCancelled else { return }
                try self.monitor.resumeEditing(link)
            } catch {
                guard let self, self.deckToken == token, !Task.isCancelled else { return }
                switch error {
                case DeckBridgeError.missingFile, DeckBridgeError.loading, LiveSlideFailure.closed, LiveSlideFailure.deleted:
                    self.missingFigure = MissingFigure(link: link, message: error.localizedDescription)
                default:
                    self.problem = error.localizedDescription
                }
            }
        }
    }
}

import Foundation

struct SlideCropDraft {
    let page: Data
    let slide: SlideLink?
    let preview: CropPreview
    let initial: SlideCrop
    let editing: Bool
    let title: String
}

extension Studio {
    func beginExportedPage(_ data: Data, slide: SlideLink?, title: String, at target: EditTarget) {
        guard canImport else { return }
        deckRequest = DeckRequest(input: .exported(data, slide, title), root: root, destination: .insert(target))
        retryDeck()
    }

    func cropFigure(path: String) {
        guard canImport, let link = monitor.links.first(where: { $0.path == path }) else { return }
        do { try flush() } catch { problem = error.localizedDescription; return }
        deckRequest = DeckRequest(input: .original, root: root, destination: .adjust(link))
        retryDeck()
    }

    func prepareCrop(_ page: Data, slide: SlideLink?, request: DeckRequest) async throws {
        guard accepts(request) else { return }
        // Refreshing an existing binding to exactly the same slide keeps the
        // previous region. A separate figure on that slide gets its own crop.
        if let slide, let link = sameFigure(request, slide: slide), let crop = link.crop {
            let output = try await cropPDF(crop, page: page)
            guard accepts(request) else { return }
            if case .insert(let target) = request.destination { try prepareFigure(at: target) }
            try monitor.relink(link, to: slide, bytes: output, crop: crop)
            rememberCropPage(page, path: link.path)
            cancelDeck()
            if case .relink = request.destination { editFigure(path: link.path) }
            else { inform(L("Figure updated with the previous crop", "已沿用原裁切范围并更新插图")) }
            return
        }
        let preview = try await Task.detached(priority: .userInitiated) {
            try SlideCropEngine.preview(page)
        }.value
        guard accepts(request) else { return }
        let editing: Bool
        if case .adjust = request.destination { editing = true } else { editing = false }
        let initial = editing ? request.existing?.crop ?? preview.suggested : preview.suggested
        let title = request.title + (slide.map { L(" · Slide \($0.initialPage)", " · 第 \($0.initialPage) 页") } ?? "")
        cropDraft = SlideCropDraft(page: page, slide: slide, preview: preview, initial: initial,
                                   editing: editing, title: title)
    }

    private func sameFigure(_ request: DeckRequest, slide: SlideLink) -> FigureLink? {
        let link: FigureLink?
        switch request.destination {
        case .adjust: return nil
        case .relink(let original): link = original
        case .insert(let target):
            guard let path = FigureEdit.imagePath(in: target.original, selection: target.range) else { return nil }
            link = monitor.links.first { $0.path == path }
        }
        guard let link, link.slide.deckPath == slide.deckPath, link.slide.slideID == slide.slideID else { return nil }
        return link
    }

    func confirmCrop(_ crop: SlideCrop) {
        guard let request = deckRequest, let draft = cropDraft, !savingCrop, accepts(request) else { return }
        savingCrop = true
        deckJob?.cancel()
        deckJob = Task { [weak self] in
            do {
                let data = try await cropPDF(crop, page: draft.page)
                guard let self, self.accepts(request) else { return }
                try self.commitCrop(request, draft: draft, crop: crop, output: data)
            } catch {
                guard let self, self.accepts(request) else { return }
                self.reportCropError(error, request: request)
            }
        }
    }

    private func commitCrop(_ request: DeckRequest, draft: SlideCropDraft, crop: SlideCrop, output: Data) throws {
        let path: String
        switch request.destination {
        case .insert(let target):
            path = try insertFigure(output, at: target, link: draft.slide, crop: crop)
            if draft.slide == nil {
                inform(L("Inserted a static PDF. Save the presentation, then choose Link Slide to enable editing.",
                         "已插入静态 PDF。请先保存演示文稿，再用「链接 PPT」启用编辑。"))
            }
        case .relink(let link):
            guard let slide = draft.slide else { throw LiveSlideFailure.unsaved }
            try monitor.relink(link, to: slide, bytes: output, crop: crop)
            path = link.path
        case .adjust(let link):
            try monitor.recrop(link, bytes: output, crop: crop)
            path = link.path
            inform(L("Crop updated", "已更新裁切范围"))
        }
        rememberCropPage(draft.page, path: path)
        cancelDeck()
        if case .relink = request.destination { editFigure(path: path) }
    }

    private func rememberCropPage(_ page: Data, path: String) {
        if let link = monitor.links.first(where: { $0.path == path }) { monitor.rememberPage(page, for: link) }
    }

    func reportCropError(_ error: Error, request: DeckRequest) {
        savingCrop = false
        cropDraft = nil
        if case .adjust(let link) = request.destination {
            switch error {
            case DeckBridgeError.missingFile, DeckBridgeError.loading, LiveSlideFailure.closed, LiveSlideFailure.deleted:
                cancelDeck()
                missingFigure = MissingFigure(link: link, message: error.localizedDescription)
                return
            default: break
            }
        }
        deckError = error.localizedDescription
    }
}

private func cropPDF(_ crop: SlideCrop, page: Data) async throws -> Data {
    try await Task.detached(priority: .userInitiated) { try SlideCropEngine.apply(crop, to: page) }.value
}

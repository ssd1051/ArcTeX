import AppKit
import PDFKit

struct LocalPreview: Identifiable {
    let id = UUID()
    let file: URL
    let block: Excerpt
    let document: PDFDocument
    let layout: InlineLayout
    let latency: Double
    let size: CGSize
    let original: PDFDocument
}

extension Studio {
    func scheduleLocalEdit(after: String) {
        localJob?.cancel()
        localJob = nil
        guard autoCompile && preferFastBuild && liveParagraphs && showPDF,
              ["tex", "ltx"].contains(file.pathExtension.lowercased()),
              let compiled = pdf, compiled.pageCount > 1 || previousDuration > 0.60,
              let index = syncIndex, let basis = compiledSources[file.standardizedFileURL.path] else {
            localPreview = nil
            return
        }
        let changedAt = ProcessInfo.processInfo.systemUptime
        let source = file
        let token = UUID()
        localID = token
        localJob = Task { [weak self] in
            defer { if self?.localID == token { self?.localJob = nil } }
            do {
                try await Task.sleep(for: .milliseconds(70))
                guard let self, self.file == source, token == self.localID else { return }
                // Resolve coordinates against the last rendered source, even
                // when several keystrokes have inserted or removed line breaks.
                guard let block = Excerpt.change(from: basis, to: after),
                      let old = Excerpt.change(from: after, to: basis),
                      let layout = self.inlineLayout(index: index, file: source, original: old,
                                                     document: compiled) else {
                    self.localPreview = nil
                    return
                }
                let bytes = try await FragmentTeX.render(fragment: block.content, preamble: self.header,
                    aux: self.auxiliary, width: layout.rect.width, size: layout.fontSize,
                    indent: layout.indent, leading: layout.lineHeight)
                guard !Task.isCancelled, token == self.localID, self.file == source,
                      self.previewStale, self.showPDF, self.autoCompile && self.liveParagraphs,
                      self.pdf === compiled else { return }
                guard let doc = PDFDocument(data: bytes), let page = doc.page(at: 0),
                      InlinePage.fits(page.bounds(for: .mediaBox).size, layout: layout) else {
                    self.localPreview = nil
                    return
                }
                self.localPreview = LocalPreview(file: source, block: block, document: doc, layout: layout,
                    latency: ProcessInfo.processInfo.systemUptime - changedAt,
                    size: page.bounds(for: .mediaBox).size, original: compiled)
            } catch is CancellationError { return }
            catch {
                // Incomplete input or unsupported macros are handled by the project build.
                if self?.localID == token { self?.localPreview = nil }
            }
        }
    }

    func clearLocalPreview() {
        localJob?.cancel()
        localJob = nil
        localID = UUID()
        localPreview = nil
    }

    func rememberCompiledSources(_ index: SyncIndex?) {
        var snapshots = [String: String]()
        var remaining = 8_388_608
        for url in (index?.inputFiles ?? []).prefix(256) where ["tex","ltx"].contains(url.pathExtension.lowercased()) {
            guard remaining > 0, let body = url == file ? text : try? Workspace.read(url),
                  body.utf8.count <= remaining else { continue }
            snapshots[url.standardizedFileURL.path] = body
            remaining -= body.utf8.count
        }
        compiledSources = snapshots
    }

    private func inlineLayout(index: SyncIndex, file: URL, original: Excerpt,
                              document: PDFDocument) -> InlineLayout? {
        let widths = (0..<document.pageCount).map { document.page(at: $0)?.bounds(for:.mediaBox).width ?? 0 }
        let acm = header.contains("{acmart}")
        guard let layout = InlineLayout.locate(index: index, file: file, block: original,
                                               pageWidths: widths, acm: acm),
              let page = document.page(at: layout.page), page.rotation == 0 else { return nil }
        return layout
    }
}

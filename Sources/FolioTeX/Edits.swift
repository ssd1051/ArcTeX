import AppKit
import SwiftUI
import PDFKit

struct EditorServices {
    var propose: ((AIProvider, String, String, @escaping @Sendable (String) -> Void) async throws -> String)?
    var diagnose: (AIInvocation, String) async throws -> String = AIWriter.diagnose
    var loadDeck: (URL) async throws -> DeckSnapshot = DeckBridge.load
    var focusSlide: (SlideLink) async throws -> Void = DeckBridge.focus
    var slides: () async throws -> [SlideWindow] = Slides.list
    var export: (SlideWindow) async throws -> Data = Slides.export
}

extension Studio {
    func validate(_ target: EditTarget) throws {
        guard target.file == file, target.original.utf8.elementsEqual(text.utf8),
              Range(target.range, in: text) != nil,
              let view = editor.textView, !view.hasMarkedText(), view.string.utf8.elementsEqual(text.utf8) else {
            throw UserIssue(L("The source has changed. Select the text or insertion point again.", "源文件已变化，请重新选择要编辑的位置。"))
        }
    }

    func apply(_ value: String, at target: EditTarget) throws {
        try validate(target)
        editor.replace(target.range, with: value)
    }

    func toggleAI() {
        if showAI { resetAI() }
        withAnimation(.snappy(duration: 0.26)) { showAI.toggle() }
    }

    func resetAI() {
        aiJob?.cancel()
        aiID = UUID()
        generating = false
        suggestion = ""
        aiError = nil
        draft = nil
    }

    func generate() {
        resetAI()
        let id = aiID
        let edit = target
        draft = edit
        generating = true
        let service = provider
        if remember { AppPreferences.shared.set(service.rawValue, forKey: "provider") }
        let input = prompt
        let propose = services.propose
        aiJob = Task { [weak self] in
            do {
                let update: @Sendable (String) -> Void = { [weak self] suggestion in
                    Task { @MainActor in
                        guard let self, id == self.aiID, self.generating else { return }
                        self.suggestion = suggestion
                    }
                }
                let value: String
                if let propose {
                    value = try await propose(service,input,edit.selected,update)
                } else {
                    guard let connection = try await self?.connections.authorizedInvocation(service) else { return }
                    value = try await AIWriter.propose(using:connection,instruction:input,selection:edit.selected,onUpdate:update)
                }
                guard let self, id == self.aiID else { return }
                self.suggestion = value
                self.generating = false
            } catch {
                guard let self, id == self.aiID else { return }
                self.aiError = error.localizedDescription
                self.generating = false
                self.suggestion = ""
            }
        }
    }

    func acceptAI() {
        guard let draft, !generating, !suggestion.isEmpty else { return }
        attempt {
            try apply(suggestion, at: draft)
            prompt = ""
            toggleAI()
            inform(L("Suggestion applied. Press ⌘Z to undo.", "已应用建议，⌘Z 可撤销"))
        }
    }

    func chooseSlide(quick: Bool, linking: Bool = false) {
        guard !importing, !slideQuerying, deckRequest == nil, openingFigure == nil else { return }
        slides = []
        slidesError = nil
        slideTarget = target
        let previous = showLinkPicker && self.linking ? linkSelection : nil
        self.linking = linking
        showLinkPicker = linking
        showSlides = !quick && !linking
        if linking {
            prepareLinkSelection(keeping: previous)
            guard !linkImages.isEmpty else { return }
        }
        slideQuerying = true
        let list = services.slides
        slideJob = Task { [weak self] in
            do {
                let windows = try await list()
                guard let self, !Task.isCancelled else { return }
                self.slides = windows
                self.slideQuerying = false
                if quick && windows.count == 1 { self.importSlide(windows[0]) }
                else if !linking { self.showSlides = true }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.slideQuerying = false
                self.slidesError = error.localizedDescription
                if !linking { self.showSlides = true }
            }
        }
    }

    func importSlide(_ window: SlideWindow) {
        guard let edit = slideTarget, !importing else { return }
        let link: SlideLink?
        do {
            if linking && !linkImages.indices.contains(linkSelection) { throw UserIssue(L("Choose a figure to link.", "请选择要链接的图片。")) }
            link = try SlideLink(window: window)
        } catch LiveSlideFailure.unsaved where !linking {
            link = nil
        } catch { slidesError = error.localizedDescription; return }
        showSlides = false
        showLinkPicker = false
        importing = true
        let export = services.export
        slideJob = Task { [weak self] in
            do {
                let pdf = try await export(window)
                guard let self, !Task.isCancelled else { return }
                self.importing = false
                self.beginExportedPage(pdf, slide: link, title: window.title, at: edit)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.importing = false
                self.problem = error.localizedDescription
            }
        }
    }

    @discardableResult
    func insertFigure(_ bytes: Data, at edit: EditTarget, link: SlideLink? = nil, crop: SlideCrop? = nil) throws -> String {
        guard PDFDocument(data: bytes)?.pageCount == 1 else { throw SlideFailure.invalidPage }
        try prepareFigure(at: edit)
        if link != nil { try monitor.requireStorage() }
        let path = try Workspace.writeFigure(bytes, in: root)
        let patch = try FigureEdit.plan(in: text, selection: edit.range, path: path)
        if let link {
            try monitor.insertLinked(path: path, slide: link, bytes: bytes, crop: crop, at: edit) {
                try applyFigure(patch, path: path, at: edit)
            }
            inform(L("Linked slide \(link.initialPage). Click Edit beside the line number to make changes.", "已链接第 \(link.initialPage) 页，点行号旁的「编辑」可修改"))
            return path
        }
        try applyFigure(patch, path: path, at: edit)
        monitor.retireReplacedFigure(edit)
        inform(patch.isReplacement ? L("Figure replaced. Press ⌘Z to undo.", "已替换插图，⌘Z 可撤销") : L("PDF inserted. Press ⌘Z to undo.", "已插入 PDF，⌘Z 可撤销"))
        return path
    }

    func prepareFigure(at edit: EditTarget) throws {
        try validate(edit)
        guard ["tex", "ltx"].contains(file.pathExtension.lowercased()), editor.textView?.isEditable == true else {
            throw UserIssue(L("Open an editable .tex file to insert a figure.", "请在可编辑的 .tex 文稿中插图。"))
        }
        try flush()
        guard try Workspace.read(file).utf8.elementsEqual(text.utf8) else {
            throw UserIssue(L("Another app changed this file. Reload it before inserting a figure.", "源文件已在外部改变，请重新载入后再插图。"))
        }
        _ = try FigureEdit.plan(in: text, selection: edit.range, path: "figures/slide.pdf")
        _ = try FigureEdit.addingGraphics(to: main == file ? text : Workspace.read(main))
    }

    func applyFigure(_ patch: FigurePatch, path: String, at edit: EditTarget) throws {
        try validate(edit)
        let preamble = main == file ? text : try Workspace.read(main)
        let updated = try FigureEdit.addingGraphics(to: preamble)
        if updated != preamble, file == main {
            let result = (text as NSString).replacingCharacters(in: patch.range, with: patch.replacement)
            let complete = try FigureEdit.addingGraphics(to: result)
            editor.replace(NSRange(location: 0, length: text.utf16.count), with: complete)
            editor.reveal((complete as NSString).range(of: path))
        } else {
            if updated != preamble { try Workspace.save(updated, to: main, baseline: preamble) }
            editor.replace(patch.range, with: patch.replacement)
        }
        try flush()
        refresh()
        if path.hasPrefix("figures/"), let folder = items.first(where: {
            $0.folder && $0.depth == 0 && $0.url.lastPathComponent == "figures"
        }), collapsed.contains(folder.url) { toggleFolder(folder.url) }
    }
}

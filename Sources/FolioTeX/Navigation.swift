import AppKit
import PDFKit

extension Studio {
    func connectNavigation() {
        preview.onDoubleClick = { [weak self] page, point, word in
            self?.jumpToSource(page: page, point: point, word: word)
        }
        editor.onDoubleClick = { [weak self] line, word in self?.jumpToPage(line: line, word: word) }
    }

    func jumpToPage(line: Int, word: String) {
        closeAssetPreview()
        let hint = syncIndex?.destination(file: file, line: line)
        let wrapped = hint.map { anchor in
            syncIndex?.spots.contains { spot in
                spot.file == file && spot.line == line && (spot.page != anchor.page ||
                    abs(spot.rect.midY - anchor.rect.midY) > 7)
            } == true
        } ?? false
        let useful = hint?.line == line && !previewStale && !wrapped
        let matched = useful ? nil : matchPDF(word: word, text: text, line: line, hint: hint)
        guard let hit = matched ?? hint else {
            inform(compiling ? L("Preparing source navigation", "正在生成定位信息") : L("No PDF match for this line", "这行没有对应的 PDF 内容"))
            return
        }
        showPDF = true
        let source = file
        navigationJob?.cancel()
        navigationJob = Task { [weak self] in
            for _ in 0..<20 {
                guard let self, !Task.isCancelled, self.file == source else { return }
                if let view = self.preview.pdfView, view.window != nil, view.document === self.pdf {
                    self.preview.reveal(page: hit.page, rect: hit.rect, word: word)
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    func jumpToSource(page: Int, point: CGPoint, word: String) {
        let hint = syncIndex?.source(page: page, point: point)
        if word.isEmpty {
            guard let hint, hint.rect.insetBy(dx: -14, dy: -12).contains(point) else { return }
        }
        let likelyMatch: Bool
        if let hint, let src = hint.file == file ? text : try? Workspace.read(hint.file) {
            let range = Self.sourceSelection(text: src, line: hint.line, word: word)
            let selected = (src as NSString).substring(with: range)
            likelyMatch = selected.caseInsensitiveCompare(word) == .orderedSame
        } else { likelyMatch = false }
        let refined = likelyMatch ? nil : matchSource(word: word, page: page, point: point, hint: hint)
        guard let hit = refined ?? hint else {
            inform(compiling ? L("Preparing source navigation", "正在生成定位信息") : L("No source match for this page", "该页没有可定位的源码"))
            return
        }
        revealSource(file: hit.file, line: hit.line, word: word)
    }

    func revealSource(file url: URL, line: Int, word: String) {
        do {
            guard url.resolvingSymlinksInPath().pathComponents.starts(with: root.resolvingSymlinksInPath().pathComponents)
            else { throw UserIssue(L("The target file is outside this project.", "目标文件在当前项目之外。")) }
            try select(url)
            let range = Self.sourceSelection(text: text, line: line, word: word)
            selection = range
            navigationJob?.cancel()
            navigationJob = Task { [weak self] in
                for _ in 0..<15 {
                    guard let self, !Task.isCancelled, self.file == url, self.selection == range else { return }
                    if self.editor.textView?.string == self.text {
                        self.editor.reveal(range)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
        } catch { problem = error.localizedDescription }
    }

    static func sourceSelection(text: String, line: Int, word: String) -> NSRange {
        let string = text as NSString
        let starts = EditorLines(text).starts
        let center = min(starts.count - 1, max(0, line - 1))
        func row(_ index: Int) -> NSRange {
            let start = starts[index]
            let range = string.lineRange(for: NSRange(location: start, length: 0))
            let value = string.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? NSRange(location: start, length: 0) : string.range(of: value, range: range)
        }
        let caret = NSRange(location: starts[center], length: 0)
        let clean = word.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            .replacingOccurrences(of: "ﬁ", with: "fi").replacingOccurrences(of: "ﬂ", with: "fl")
        guard !clean.isEmpty, clean.utf16.count < 128 else { return caret }
        for delta in [0,-1,1,-2,2,-3,3,-4,4] where starts.indices.contains(center + delta) {
            let match = string.range(of: clean, options: [.caseInsensitive, .diacriticInsensitive], range: row(center + delta))
            if match.location != NSNotFound { return match }
        }
        return caret
    }
}

import Foundation

extension Studio {
    func prepareLinkSelection(keeping previous: Int?) {
        let images = FigureEdit.images(in: text)
        linkImages = images
        let caret = selection
        let current = images.firstIndex { item in
            caret.location >= item.range.location && NSMaxRange(caret) <= NSMaxRange(item.range)
        }
        linkSelection = -1
        let index = previous ?? current ?? (images.count == 1 ? 0 : -1)
        if images.indices.contains(index) { selectLinkImage(index) }
    }

    func selectLinkImage(_ index: Int) {
        guard linkImages.indices.contains(index), let edit = slideTarget, edit.original == text else {
            linkSelection = -1
            return
        }
        linkSelection = index
        let range = linkImages[index].range
        slideTarget = EditTarget(file: file, original: text, range: range)
    }

    func locateLink(_ link: FigureLink) {
        attempt {
            let source = root.appendingPathComponent(link.source)
            try select(source)
            guard let hit = FigureEdit.images(in: text).first(where: { $0.path == link.path }) else {
                throw UserIssue(L("The source file no longer references this figure.", "源文件已不再引用这张图片。"))
            }
            selection = hit.range
            DispatchQueue.main.async { [weak self] in
                guard let self, self.file == source else { return }
                self.editor.reveal(hit.range)
            }
        }
    }
}

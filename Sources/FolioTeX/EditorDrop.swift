import AppKit

/// Finder may advertise both a URL and the filename as text. A file drop
/// always takes this route so a rejected file never becomes literal LaTeX.
@MainActor
class EditorFileDropView: NSTextView {
    weak var navigationBridge: EditorBridge?
    var editingTeX = false
    private(set) var fileDropOffset: Int? {
        didSet { if oldValue != fileDropOffset { needsDisplay = true } }
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + super.acceptableDragTypes.filter { $0 != .fileURL }
    }

    override func updateDragTypeRegistration() {
        super.updateDragTypeRegistration()
        if !registeredDraggedTypes.contains(.fileURL) {
            registerForDraggedTypes(registeredDraggedTypes + [.fileURL])
        }
    }

    private func fileTarget(_ drag: NSDraggingInfo) -> (URL, Int)? {
        guard editingTeX, isEditable, !hasMarkedText(), navigationBridge?.onFileDrop != nil,
              drag.draggingSourceOperationMask.contains(.copy),
              let items = drag.draggingPasteboard.pasteboardItems, items.count == 1,
              let raw = items.first?.string(forType: .fileURL),
              let url = URL(string: raw), url.isFileURL, !url.hasDirectoryPath,
              (url.host ?? "").isEmpty || url.host == "localhost",
              ["ppt", "pptx", "pptm", "pps", "ppsx", "ppsm", "png", "jpg", "jpeg", "pdf"]
                .contains(url.pathExtension.lowercased()) else { return nil }
        let point = convert(drag.draggingLocation, from: nil)
        let offset = characterIndexForInsertion(at: point)
        guard offset <= (textStorage?.length ?? 0) else { return nil }
        return (url, offset)
    }

    override func dragOperation(for drag: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        guard drag.draggingPasteboard.types?.contains(.fileURL) == true else {
            return super.dragOperation(for: drag, type: type)
        }
        guard let (_, index) = fileTarget(drag) else {
            cleanUpAfterDragOperation()
            return []
        }
        // Retain AppKit's exact insertion caret and automatic edge scrolling.
        _ = super.dragOperation(for: drag, type: type)
        fileDropOffset = index
        return .copy
    }

    override func cleanUpAfterDragOperation() {
        fileDropOffset = nil
        super.cleanUpAfterDragOperation()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingPasteboard.types?.contains(.fileURL) == true else {
            return super.performDragOperation(sender)
        }
        defer { cleanUpAfterDragOperation() }
        guard let (url, offset) = fileTarget(sender), let drop = navigationBridge?.onFileDrop else { return false }
        drop(url, offset)
        return true
    }
}

extension EditorTextView {
    func refreshFigureRows() {
        guard let ruler = enclosingScrollView?.verticalRulerView as? EditorFigureRuler else { return }
        guard editingTeX, let linked = navigationBridge?.linkedFigurePaths, !linked.isEmpty else {
            ruler.figureRows = [:]
            return
        }
        let images = FigureEdit.images(in: string).filter { linked.contains($0.path) }
        let groups = Dictionary(grouping: images) { lines.index(at: $0.range.location) }
        ruler.figureRows = groups.mapValues { row in
            row.reduce([String]()) { $0.contains($1.path) ? $0 : $0 + [$1.path] }
        }
    }
}

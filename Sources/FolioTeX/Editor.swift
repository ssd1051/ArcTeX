import AppKit
import SwiftUI

private extension NSRange {
    func isValid(in source: String) -> Bool {
        let limit = source.utf16.count
        guard location >= 0, location <= limit, length >= 0, length <= limit - location else { return false }
        return Range(self, in: source) != nil
    }
}

@MainActor
final class EditorBridge {
    weak var textView: NSTextView?
    var onDoubleClick: ((Int, String) -> Void)?
    var onDiagnostic: ((Int) -> Void)?
    var diagnosticMarks: [Int: String] = [:] {
        didSet {
            guard oldValue != diagnosticMarks else { return }
            (textView as? EditorTextView)?.refreshDiagnostics()
        }
    }
    var onFileDrop: ((URL, Int) -> Void)?
    var onEditFigure: ((String) -> Void)?
    var onCropFigure: ((String) -> Void)?
    var linkedFigurePaths: Set<String> = [] {
        didSet {
            guard oldValue != linkedFigurePaths else { return }
            (textView as? EditorTextView)?.refreshFigureRows()
        }
    }

    private func target(_ range: NSRange) -> NSTextView? {
        guard let view = textView, !view.hasMarkedText(), range.isValid(in: view.string) else { return nil }
        return view
    }

    func replace(_ range: NSRange, with string: String) {
        guard let view = target(range), view.isEditable else { return }
        view.window?.makeFirstResponder(view)
        view.breakUndoCoalescing()
        view.insertText(string, replacementRange: range)
        view.breakUndoCoalescing()
        view.scrollRangeToVisible(view.selectedRange())
    }

    func reveal(_ range: NSRange) {
        guard let view = target(range) else { return }
        view.window?.makeFirstResponder(view)
        view.setSelectedRange(range)
        view.scrollRangeToVisible(range)
        if range.length > 0, view.window != nil { view.showFindIndicator(for: range) }
    }

    func find() {
        guard let view = textView else { return }
        view.window?.makeFirstResponder(view)
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        view.performFindPanelAction(item)
    }
}

@MainActor
struct SourceEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    let file: URL
    let fontSize: CGFloat
    let bridge: EditorBridge

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeScroll() }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
        private var parent: SourceEditor
        private weak var view: EditorTextView?
        private var refreshing = false
        private var editedRange: NSRange?
        private let history = UndoManager()

        init(_ parent: SourceEditor) { self.parent = parent }

        func makeScroll() -> NSScrollView {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 540))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.automaticallyAdjustsContentInsets = false
            let editor = EditorTextView.create(size: scroll.contentSize)
            self.view = editor
            scroll.documentView = editor
            let ruler = EditorRuler(scrollView: scroll, orientation: .verticalRuler)
            ruler.clipsToBounds = true
            ruler.reservedThicknessForMarkers = 0
            ruler.reservedThicknessForAccessoryView = 0
            ruler.ruleThickness = 59
            scroll.verticalRulerView = ruler
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
            ruler.observeViewport(scroll)
            editor.delegate = self
            editor.textStorage?.delegate = self
            update(parent, initial: true)
            return scroll
        }

        func detach() {
            if parent.bridge.textView === view { parent.bridge.textView = nil }
            view?.textStorage?.delegate = nil
            view?.delegate = nil
            view?.navigationBridge = nil
            view?.refreshFigureRows()
            view?.refreshDiagnostics()
        }

        func update(_ next: SourceEditor, initial: Bool = false) {
            // An undo can trigger layout before NSTextView publishes the changed
            // text. Applying the stale binding here would clear the active undo
            // group and register its inverse on the same stack indefinitely.
            guard !refreshing, !history.isUndoing, !history.isRedoing, let view else { return }
            let switched = initial || parent.file != next.file
            refreshing = true
            defer { refreshing = false }
            let newBridge = parent.bridge !== next.bridge
            if newBridge { parent.bridge.textView = nil }
            if newBridge || switched {
                (view.enclosingScrollView?.verticalRulerView as? EditorFigureRuler)?.invalidateFigureMenus()
            }
            parent = next
            next.bridge.textView = view
            view.navigationBridge = next.bridge
            view.editingTeX = ["tex", "ltx"].contains(next.file.pathExtension.lowercased())
            if switched, view.hasMarkedText() {
                view.inputContext?.discardMarkedText()
                view.unmarkText()
            }
            guard !view.hasMarkedText() else { return }
            let reload = switched || !view.string.utf8.elementsEqual(next.text.utf8)
            let resize = initial || view.font?.pointSize != next.fontSize
            let anchor = resize && !reload ? SourceZoomAnchor(view) : nil
            if reload {
                view.breakUndoCoalescing()
                view.string = next.text
                history.removeAllActions()
                editedRange = nil
            }
            if resize || reload {
                view.format(size: next.fontSize)
                view.refreshSyntax(around: nil)
            } else if newBridge {
                view.refreshFigureRows()
                view.refreshDiagnostics()
            }
            let valid = next.selection.isValid(in: next.text)
            let range = valid ? next.selection : NSRange(location: 0, length: 0)
            if switched || view.selectedRange() != range {
                view.setSelectedRange(range)
                view.scrollRangeToVisible(range)
                view.refreshCursor()
            }
            anchor?.restore(view)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { history }

        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range: NSRange, changeInLength delta: Int) {
            guard !refreshing, mask.contains(.editedCharacters) else { return }
            editedRange = editedRange.map { NSUnionRange($0, range) } ?? range
        }

        func textDidChange(_ notification: Notification) {
            guard !refreshing, let view, !view.hasMarkedText() else { return }
            refreshing = true
            defer { refreshing = false }
            view.refreshSyntax(around: editedRange)
            editedRange = nil
            if !parent.text.utf8.elementsEqual(view.string.utf8) { parent.text = view.string }
            syncCursor(view)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !refreshing, editedRange == nil, let view, !view.hasMarkedText() else { return }
            syncCursor(view)
        }

        private func syncCursor(_ view: EditorTextView) {
            let selection = view.selectedRange()
            if parent.selection != selection { parent.selection = selection }
            view.refreshCursor()
        }
    }
}

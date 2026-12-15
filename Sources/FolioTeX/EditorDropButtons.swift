import AppKit

/// The ruler owns one real, accessible button per visible linked line. They
/// stay outside the text storage, so undo, copying, and LaTeX are unaffected.
@MainActor
class EditorFigureRuler: NSRulerView {
    var figureRows = [Int: [String]]() {
        didSet {
            guard oldValue != figureRows || !figureRows.isEmpty else { return }
            needsDisplay = true
            needsLayout = true
        }
    }

    func observeViewport(_ scroll: NSScrollView) {
        for view in [scroll.contentView, scroll.documentView].compactMap({ $0 }) {
            view.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                                    name: NSView.frameDidChangeNotification, object: view)
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                                name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @objc private func viewportChanged() {
        let editor = scrollView?.documentView as? EditorTextView
        if !figureRows.isEmpty || editor?.navigationBridge?.diagnosticMarks.isEmpty == false { needsLayout = true }
    }

    override func layout() {
        super.layout()
        let existing = subviews.compactMap { $0 as? EditorFigureButton }
        guard !figureRows.isEmpty, let editor = scrollView?.documentView as? EditorTextView,
              let layout = editor.layoutManager, let container = editor.textContainer else {
            existing.forEach { $0.removeFromSuperview() }
            return
        }
        let clip = editor.visibleRect.offsetBy(dx: -editor.textContainerOrigin.x, dy: -editor.textContainerOrigin.y)
        let glyphs = layout.glyphRange(forBoundingRect: clip, in: container)
        let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let rows = editor.lines.index(at: range.location)...editor.lines.index(at: NSMaxRange(range))
        var used = 0
        for line in rows {
            guard let paths = figureRows[line],
                  let rect = editor.fragment(at: editor.lines.starts[line]), rect.intersects(editor.visibleRect) else { continue }
            let row = convert(rect, from: editor)
            let height = min(19, row.height - 1)
            let width = min(39, bounds.width - 4)
            let button = used < existing.count ? existing[used] : EditorFigureButton(frame: .zero)
            if button.superview == nil { addSubview(button) }
            button.configure(line: line, paths: paths)
            button.frame = NSRect(x: bounds.width - width - 2, y: round(row.midY - height / 2),
                                  width: width, height: height)
            used += 1
        }
        existing.dropFirst(used).forEach { $0.removeFromSuperview() }
    }

    func invalidateFigureMenus() {
        figureRows = [:]
        subviews.compactMap { $0 as? EditorFigureButton }.forEach { $0.removeFromSuperview() }
    }

    fileprivate func perform(_ operation: FigureOperation, path: String, on line: Int) {
        guard let editor = scrollView?.documentView as? EditorTextView, editor.editingTeX, !editor.hasMarkedText(),
              figureRows[line]?.contains(path) == true, let bridge = editor.navigationBridge,
              bridge.textView === editor, bridge.linkedFigurePaths.contains(path) else { return }
        switch operation {
        case .powerPoint: bridge.onEditFigure?(path)
        case .crop: bridge.onCropFigure?(path)
        }
    }
}

private enum FigureOperation: Int, CaseIterable {
    case powerPoint, crop

    var title: String {
        switch self {
        case .powerPoint: return L("Edit in PowerPoint", "在 PowerPoint 中编辑")
        case .crop: return L("Adjust Crop…", "调整裁切范围…")
        }
    }

    var symbol: String {
        switch self {
        case .powerPoint: return "rectangle.on.rectangle.angled"
        case .crop: return "crop"
        }
    }
}

@MainActor
private final class EditorFigureButton: NSButton {
    private var paths: [String] = []
    private var line = -1
    private var hovering = false
    private static let accent = EditorInk.shade(0xAB441F, 0xFFA47D)

    override init(frame: NSRect) {
        super.init(frame: frame)
        target = self
        action = #selector(activate)
        isBordered = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    func configure(line: Int, paths: [String]) {
        let buttonTitle = L("Edit ▾", "编辑 ▾")
        guard self.paths != paths || self.line != line || title != buttonTitle else { return }
        title = buttonTitle
        self.paths = paths
        self.line = line
        menu = actions(for: paths)
        let label = L("Line \(line + 1) · Edit in PowerPoint or adjust the crop\n",
                      "第 \(line + 1) 行 · 在 PowerPoint 中编辑或调整裁切范围\n") + paths.joined(separator: "\n")
        toolTip = label
        setAccessibilityLabel(label)
        needsDisplay = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let tone = Self.accent
        tone.withAlphaComponent(isHighlighted ? 0.28 : (hovering ? 0.18 : 0.105)).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0.5), xRadius: 5, yRadius: 5).fill()
        let label = title as NSString
        let style: [NSAttributedString.Key: Any] = [.foregroundColor: tone,
                                                   .font: NSFont.systemFont(ofSize: 10, weight: .semibold)]
        let size = label.size(withAttributes: style)
        label.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                   withAttributes: style)
    }

    private func actions(for paths: [String]) -> NSMenu {
        let root = NSMenu()
        for path in paths {
            let destination: NSMenu
            if paths.count == 1 {
                destination = root
            } else {
                destination = NSMenu(title: path)
                let group = root.addItem(withTitle: path, action: nil, keyEquivalent: "")
                group.submenu = destination
            }
            for operation in FigureOperation.allCases {
                let item = destination.addItem(withTitle: operation.title, action: #selector(choose(_:)), keyEquivalent: "")
                item.target = self
                item.tag = operation.rawValue
                item.representedObject = path
                item.image = NSImage(systemSymbolName: operation.symbol, accessibilityDescription: nil)
            }
        }
        return root
    }

    @objc private func activate() {
        menu?.popUp(positioning: nil, at: NSPoint(x: bounds.maxX, y: bounds.midY), in: self)
    }

    @objc private func choose(_ item: NSMenuItem) {
        // A nested menu loop can outlive a document change or a recycled ruler button.
        guard let menu, item.menu === menu || item.menu?.supermenu === menu,
              let operation = FigureOperation(rawValue: item.tag),
              let path = item.representedObject as? String, paths.contains(path),
              let ruler = superview as? EditorFigureRuler else { return }
        ruler.perform(operation, path: path, on: line)
    }
}

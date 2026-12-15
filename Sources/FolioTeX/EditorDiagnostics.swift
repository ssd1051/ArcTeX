import AppKit

/// Diagnostic positions belong to the current native editor. They never become
/// attributed strings, so copying, undo, and incremental syntax coloring are independent.
extension EditorTextView {
    static let errorInk = EditorInk.shade(0xCF373C, 0xFF7778)

    func refreshDiagnostics() {
        needsDisplay = true
        guard let ruler = enclosingScrollView?.verticalRulerView else { return }
        ruler.needsLayout = true
        ruler.needsDisplay = true
    }

    func diagnosticBackgrounds(in area: NSRect) -> [NSRect] {
        guard let marks = navigationBridge?.diagnosticMarks, !marks.isEmpty,
              let layout = layoutManager, let container = textContainer else { return [] }
        let origin = textContainerOrigin
        let visible = area.intersection(visibleRect)
        guard !visible.isEmpty else { return [] }
        let clip = visible.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: clip, in: container)
        var rows = [NSRect]()
        if glyphs.length > 0 {
            layout.enumerateLineFragments(forGlyphRange: glyphs) { frame, _, _, range, _ in
                let offset = layout.characterIndexForGlyph(at: range.location)
                guard marks[self.lines.index(at: offset) + 1] != nil else { return }
                let rect = NSRect(x: 0, y: frame.minY + origin.y, width: self.bounds.width, height: frame.height)
                if visible.intersects(rect) { rows.append(rect) }
            }
        }
        if let end = lines.starts.last, end == textStorage?.length, marks[lines.starts.count] != nil,
           let row = fragment(at: end), visible.intersects(row) {
            rows.append(NSRect(x: 0, y: row.minY, width: bounds.width, height: row.height))
        }
        return rows
    }
}

extension EditorRuler {
    func layoutDiagnostics() {
        let current = subviews.compactMap { $0 as? EditorDiagnosticButton }
        guard let editor = scrollView?.documentView as? EditorTextView,
              let marks = editor.navigationBridge?.diagnosticMarks, !marks.isEmpty,
              let layout = editor.layoutManager, let container = editor.textContainer else {
            current.forEach { $0.removeFromSuperview() }
            return
        }
        let origin = editor.textContainerOrigin
        let viewport = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = editor.lines.index(at: range.location)
        let last = editor.lines.index(at: NSMaxRange(range))
        var used = 0
        for index in first...last {
            guard let message = marks[index + 1], let rect = editor.fragment(at: editor.lines.starts[index]),
                  rect.intersects(editor.visibleRect) else { continue }
            let row = convert(rect, from: editor)
            let side = min(16, max(1, row.height - 1))
            let button = used < current.count ? current[used] : EditorDiagnosticButton(frame: .zero)
            if button.superview == nil { addSubview(button) }
            button.configure(line: index + 1, message: message)
            button.frame = NSRect(x: 1, y: round(row.midY - side / 2), width: 16, height: side)
            used += 1
        }
        current.dropFirst(used).forEach { $0.removeFromSuperview() }
    }
}

@MainActor
final class EditorDiagnosticButton: NSButton {
    private(set) var line = 0
    private var message = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        target = self
        action = #selector(openDiagnostic)
    }

    required init?(coder: NSCoder) { nil }

    func configure(line: Int, message: String) {
        let label = L("Line \(line) · \(message)", "第 \(line) 行 · \(message)")
        guard self.line != line || self.message != message || toolTip != label else { return }
        self.line = line
        self.message = message
        toolTip = label
        setAccessibilityLabel(label)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height) - 3
        guard side > 0 else { return }
        let dot = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        EditorTextView.errorInk.withAlphaComponent(isHighlighted ? 0.72 : 1).setFill()
        NSBezierPath(ovalIn: dot).fill()
        let label = "!" as NSString
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: side * 0.78, weight: .heavy),
                                                    .foregroundColor: NSColor.white]
        let size = label.size(withAttributes: style)
        label.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                   withAttributes: style)
    }

    @objc private func openDiagnostic() {
        guard let ruler = superview as? EditorRuler,
              let view = ruler.scrollView?.documentView as? EditorTextView,
              let bridge = view.navigationBridge, bridge.textView === view,
              bridge.diagnosticMarks[line] == message, line > 0, line <= view.lines.starts.count else { return }
        bridge.onDiagnostic?(line)
    }
}

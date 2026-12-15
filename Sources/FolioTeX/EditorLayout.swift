import AppKit

/// Offsets use UTF-16 because AppKit selection and layout APIs do.
struct EditorLines {
    let starts: [Int]

    init(_ source: String) {
        let text = source as NSString
        var offsets = [0]
        var cursor = 0
        while cursor < text.length {
            var end = 0
            var contentEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
            if end > contentEnd { offsets.append(end) }
            cursor = end
        }
        starts = offsets
    }

    func index(at offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while low + 1 < high {
            let middle = (low + high) / 2
            if starts[middle] > offset { high = middle } else { low = middle }
        }
        return low
    }
}

@MainActor
enum EditorInk {
    static func shade(_ day: Int, _ night: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    static let paper = shade(0xffffff, 0x1e1f24)
    static let text = shade(0x262d3d, 0xe6e7ed)
    static let command = shade(0x5746bf, 0xb8abff)
    static let number = shade(0x9298a8, 0x83899c)
    static let rules: [(NSRegularExpression, NSColor)] = [
        (#"\{[^{}\r\n]*\}"#, shade(0x147160, 0x75d3b5)),
        (#"\\(?:[a-zA-Z@]+\*?|[^\s])"#, command),
        (#"(?<!\\)\$\$?(?:[^$\\\r\n]|\\.)*\$\$?|\\\(.*?\\\)|\\\[.*?\\\]"#, shade(0xa04a14, 0xf7b27f)),
        (#"(?<!\\)%[^\r\n]*"#, shade(0x7b8192, 0x939aac))
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static func paint(_ source: String, layout: NSLayoutManager, around edit: NSRange?) {
        let text = source as NSString
        let all = NSRange(location: 0, length: text.length)
        // Inserting a newline can split an existing comment or formula. Include
        // the first character beyond the edit so the new logical line is reset.
        let start = min(edit?.location ?? 0, text.length)
        let end = min(edit.map { NSMaxRange($0) + 1 } ?? all.length, text.length)
        let range = text.lineRange(for: NSRange(location: start, length: end - start))
        guard range.length > 0 else { return }
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        for (rule, color) in rules {
            rule.enumerateMatches(in: source, range: range) { match, _, _ in
                guard let match else { return }
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range)
            }
        }
    }
}

@MainActor
final class EditorTextView: EditorFileDropView {
    private(set) var lines = EditorLines("")

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2, !hasMarkedText(),
              event.modifierFlags.intersection([.control, .command, .shift, .option]).isEmpty,
              let jump = navigationBridge?.onDoubleClick else { return }
        let selection = selectedRange()
        guard let range = Range(selection, in: string) else { return }
        let word = string[range].trimmingCharacters(in: .whitespacesAndNewlines)
        jump(lines.index(at: selection.location) + 1, word)
    }

    static func create(size: NSSize) -> EditorTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: size.width, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        container.widthTracksTextView = true
        container.lineFragmentPadding = 1
        let view = EditorTextView(frame: NSRect(origin: .zero, size: size), textContainer: container)
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 13, height: 16)
        view.configureEditing()
        view.updateDragTypeRegistration()
        return view
    }

    private func configureEditing() {
        isRichText = false
        importsGraphics = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticTextCompletionEnabled = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        allowsUndo = true
        usesRuler = false
        backgroundColor = EditorInk.paper
        insertionPointColor = EditorInk.command
        selectedTextAttributes = [.backgroundColor: EditorInk.command.withAlphaComponent(0.2)]
    }

    func format(size: CGFloat) {
        let typeface = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = max(3, size * 0.33)
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.tabStops = []
        paragraph.defaultTabInterval = size * 2.4
        defaultParagraphStyle = paragraph
        font = typeface
        textColor = EditorInk.text
        let attributes: [NSAttributedString.Key: Any] = [
            .font: typeface, .foregroundColor: EditorInk.text, .paragraphStyle: paragraph, .ligature: 0
        ]
        typingAttributes = attributes
        if let storage = textStorage {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
    }

    func refreshSyntax(around edit: NSRange?) {
        lines = EditorLines(string)
        if navigationBridge?.diagnosticMarks.isEmpty == false { refreshDiagnostics() }
        refreshFigureRows()
        if let layoutManager { EditorInk.paint(string, layout: layoutManager, around: edit) }
        let digits = CGFloat(max(3, String(lines.starts.count).count))
        let thickness = max(59, ceil(22 + digits * (font?.pointSize ?? 14) * 0.64))
        if let ruler = enclosingScrollView?.verticalRulerView, ruler.ruleThickness != thickness {
            ruler.ruleThickness = thickness
        }
        refreshCursor()
    }

    func refreshCursor() {
        needsDisplay = true
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    func fragment(at offset: Int) -> NSRect? {
        guard let layoutManager, let storage = textStorage, offset <= storage.length else { return nil }
        if offset == storage.length, lines.starts.last == offset {
            return layoutManager.extraLineFragmentRect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        }
        guard storage.length > 0 else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(offset, storage.length - 1))
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        let highlights = diagnosticBackgrounds(in: rect)
        if !highlights.isEmpty {
            Self.errorInk.withAlphaComponent(0.085).setFill()
            for highlight in highlights { highlight.fill() }
        }
        let range = selectedRange()
        if let offset = fileDropOffset, let row = fragment(at: offset), row.intersects(rect) {
            EditorInk.command.withAlphaComponent(0.12).setFill()
            NSRect(x: 0, y: row.minY, width: bounds.width, height: row.height).fill()
        }
        guard range.length == 0, navigationBridge?.diagnosticMarks[lines.index(at: range.location) + 1] == nil,
              let row = fragment(at: range.location), row.intersects(rect) else { return }
        EditorInk.command.withAlphaComponent(0.052).setFill()
        NSRect(x: 0, y: row.minY, width: bounds.width, height: row.height).fill()
    }
}

@MainActor
final class EditorRuler: EditorFigureRuler {
    override func layout() {
        super.layout()
        layoutDiagnostics()
    }

    override func draw(_ dirtyRect: NSRect) {
        EditorInk.paper.setFill()
        // On newer AppKit versions the invalidated region can extend outside
        // the ruler. Never paint over the adjacent source or toolbar.
        bounds.intersection(dirtyRect).fill()
        guard let editor = scrollView?.documentView as? EditorTextView,
              let layout = editor.layoutManager, let container = editor.textContainer else { return }
        let viewport = editor.visibleRect.offsetBy(dx: -editor.textContainerOrigin.x, dy: -editor.textContainerOrigin.y)
        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = editor.lines.index(at: characters.location)
        let last = editor.lines.index(at: NSMaxRange(characters))
        let current = editor.lines.index(at: editor.selectedRange().location)
        let size = max(10, (editor.font?.pointSize ?? 14) - 3)
        for line in first...last where figureRows[line] == nil {
            guard let rect = editor.fragment(at: editor.lines.starts[line]) else { continue }
            let row = convert(rect, from: editor)
            let label = String(line + 1) as NSString
            let failed = editor.navigationBridge?.diagnosticMarks[line + 1] != nil
            let style: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: failed || line == current ? .semibold : .regular),
                .foregroundColor: failed ? EditorTextView.errorInk : (line == current ? EditorInk.command : EditorInk.number)
            ]
            let extent = label.size(withAttributes: style)
            let origin = NSPoint(x: bounds.width - extent.width - 4, y: row.midY - extent.height / 2 - 1)
            label.draw(at: origin, withAttributes: style)
        }
    }
}

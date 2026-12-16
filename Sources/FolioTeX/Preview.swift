import AppKit
import SwiftUI
import PDFKit

@MainActor
final class PreviewBridge: ObservableObject {
    @Published var page: Int = 1
    @Published var percent: Int = 100
    fileprivate weak var reader: PaperReader?
    var onDoubleClick: ((Int, CGPoint, String) -> Void)?

    var pdfView: PDFView? { reader }

    var visiblePageIndex: Int {
        guard let reader, let current = reader.currentPage, let document = reader.document else {
            return max(0, page - 1)
        }
        let index = document.index(for: current)
        return index == NSNotFound ? 0 : index
    }

    func reveal(page: Int, rect: CGRect, word: String) {
        reader?.showSourceLocation(page: page, rect: rect, word: word)
    }

    func zoom(_ factor: CGFloat, at point: CGPoint? = nil) {
        guard let reader, factor.isFinite, factor > 0 else { return }
        (reader.window as? ZoomWorkspaceWindow)?.prefer(.preview)
        let next = min(max(8,reader.scaleFactor),max(min(0.01,reader.scaleFactor),reader.scaleFactor * factor))
        guard next != reader.scaleFactor else { return }
        reader.preservingZoomAnchor(point) {
            reader.autoScales = false
            reader.updateScaleLimits()
            reader.scaleFactor = next
        }
        reader.synchronize()
    }

    func fit() {
        guard let reader else { return }
        (reader.window as? ZoomWorkspaceWindow)?.prefer(.preview)
        reader.preservingZoomAnchor(nil) {
            reader.adjustMargins()
            reader.autoScales = true
            reader.updateScaleLimits()
        }
        reader.synchronize()
    }

    func step(_ delta: Int) {
        guard let reader, let document = reader.document, let page = reader.currentPage,
              document.pageCount > 0 else { return }
        let index = document.index(for: page)
        let jump = min(max(-index, delta), document.pageCount - 1 - index)
        guard jump != 0, let target = document.page(at: index + jump) else { return }
        reader.go(to: target)
        reader.synchronize()
    }
}

@MainActor
struct PaperPreview: NSViewRepresentable {
    let document: PDFDocument
    @ObservedObject var bridge: PreviewBridge
    var proof: LocalPreview? = nil

    func makeReader() -> PaperReader {
        let view = PaperReader(frame: NSRect(x: 0, y: 0, width: 480, height: 600))
        view.configure(bridge)
        view.replaceDocument(document)
        view.presentInline(proof)
        return view
    }

    func makeNSView(context: Context) -> PaperReader { makeReader() }

    func updateNSView(_ view: PaperReader, context: Context) {
        if bridge.reader !== view { view.attach(bridge) }
        view.replaceDocument(document)
        view.presentInline(proof)
    }

    static func dismantleNSView(_ view: PaperReader, coordinator: ()) {
        view.detach()
    }
}

@MainActor
final class PaperReader: PDFView {
    private(set) weak var bridge: PreviewBridge?
    private var mouseMonitor: Any?
    var clearHighlight: Task<Void, Never>?
    weak var spotlight: NSView?
    var inlinePage: InlinePage?
    weak var readingCover: ReadingCover?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        trackClicks()
    }

    private func trackClicks() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        guard window != nil, bridge != nil else { return }
        // PDFKit handles clicks inside private descendant views. A local
        // monitor sees those events before the inner views consume them.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handleNavigationClick(event) == true }
            return consumed ? nil : event
        }
    }
    private var updateQueued = false

    func configure(_ bridge: PreviewBridge) {
        displayMode = .singlePageContinuous
        displayDirection = .vertical
        displaysPageBreaks = true
        pageBreakMargins = NSEdgeInsets(top: 15, left: 18, bottom: 15, right: 18)
        pageShadowsEnabled = true
        backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.087, green: 0.093, blue: 0.116, alpha: 1)
                : NSColor(srgbRed: 0.929, green: 0.937, blue: 0.961, alpha: 1)
        }
        minScaleFactor = 0.01
        maxScaleFactor = 8
        autoScales = true
        attach(bridge)
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged, .PDFViewDocumentChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(scheduleUpdate), name: name, object: self)
        }
    }

    func attach(_ next: PreviewBridge) {
        if bridge?.reader === self { bridge?.reader = nil }
        bridge = next
        next.reader = self
        trackClicks()
        scheduleUpdate()
    }

    func detach() {
        presentInline(nil)
        readingCover?.finish()
        if bridge?.reader === self { bridge?.reader = nil }
        bridge = nil
        trackClicks()
        dismissSpotlight()
        NotificationCenter.default.removeObserver(self)
    }

    // PDFKit emits several intermediate values within a single SwiftUI update.
    // Publish only once after layout and position restoration finish.
    @objc private func scheduleUpdate() {
        guard !updateQueued else { return }
        updateQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.updateQueued = false
            self?.synchronize()
        }
    }

    func synchronize() {
        guard let bridge, bridge.reader === self else { return }
        let index = currentPage.flatMap { document?.index(for: $0) } ?? 0
        let page = index == NSNotFound ? 1 : index + 1
        if bridge.page != page { bridge.page = page }
        guard scaleFactor.isFinite && scaleFactor > 0 else { return }
        let percent = Int((scaleFactor * 100).rounded())
        if bridge.percent != percent { bridge.percent = percent }
    }

    override func setFrameSize(_ size: NSSize) {
        guard frame.size != size else { return }
        super.setFrameSize(size)
        if autoScales { adjustMargins(); updateScaleLimits() }
    }

    // PDFKit resets its scale limits when attaching a new document or
    // re-enabling autoScales. Wide figures need to fit below its 10% default.
    func updateScaleLimits() {
        guard document != nil else { return }
        let fit = scaleFactorForSizeToFit
        let fitting = autoScales
        guard !fitting || (fit.isFinite && fit > 0 && fit < 0.1) else { return }
        if minScaleFactor > 0.01 { minScaleFactor = 0.01 }
        if maxScaleFactor < 8 { maxScaleFactor = 8 }
        if fitting {
            if scaleFactor > fit + 0.001 { scaleFactor = fit }
            if !autoScales { autoScales = true }
        }
    }

    // PDFKit expresses the gap in page points. Compensate for the current
    // magnification to keep the visible gutter at 18 screen points.
    func adjustMargins() {
        guard let first = document?.page(at: 0), bounds.width > 60 else { return }
        let box = first.bounds(for: displayBox)
        let width = first.rotation % 180 == 0 ? box.width : box.height
        let gap = width * 18 / (bounds.width - 36)
        guard gap.isFinite, abs(pageBreakMargins.left - gap) > 0.1 else { return }
        pageBreakMargins = NSEdgeInsets(top: gap, left: gap, bottom: gap, right: gap)
        layoutDocumentView()
    }

    func replaceDocument(_ next: PDFDocument) {
        guard document !== next else { return }
        dismissSpotlight()
        readingCover?.finish()
        let reading = ReadingAnchor(self)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            document = next
            adjustMargins()
            updateScaleLimits()
            reading?.restore(self, in: next)
            layoutSubtreeIfNeeded()
            if reading != nil { readingCover = ReadingCover.install(on: self) }
        }
        CATransaction.commit()
        scheduleUpdate()
    }
}

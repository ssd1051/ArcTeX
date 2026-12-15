import AppKit
import Combine
import SwiftUI

/// A stable anchor for the lifetime of the status button. The popover follows
/// its own fitting size instead of retaining the size of the longest list.
struct LinkPopover: NSViewRepresentable {
    let studio: Studio
    let monitor: LinkMonitor
    @Binding var visible: Bool

    func makeNSView(context: Context) -> LinkPopoverAnchor { LinkPopoverAnchor(frame:.zero) }

    func updateNSView(_ anchor: LinkPopoverAnchor, context: Context) {
        if visible && (!monitor.links.isEmpty || monitor.failure != nil) {
            let binding = $visible
            anchor.present(studio:studio, monitor:monitor) {
                DispatchQueue.main.async { binding.wrappedValue = false }
            }
        } else {
            anchor.close()
        }
    }

    static func dismantleNSView(_ anchor: LinkPopoverAnchor, coordinator: ()) { anchor.close() }
}

@MainActor
final class LinkPopoverAnchor: NSView, NSPopoverDelegate {
    let popover = NSPopover()
    private var contents: NSHostingController<LinkManager>?
    private var observer: AnyCancellable?
    private var onDismiss: (() -> Void)?
    private var resizing = false
    private var didShow = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func present(studio: Studio, monitor: LinkMonitor, dismiss: @escaping () -> Void) {
        guard contents == nil else { return }
        onDismiss = dismiss
        let panel = LinkManager(studio:studio, monitor:monitor, close:{ [weak self] in self?.close() })
        let host = NSHostingController(rootView:panel)
        host.sizingOptions = []
        contents = host
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false
        popover.contentViewController = host
        observer = monitor.objectWillChange.sink { [weak self, weak monitor] _ in
            self?.requestLayout(monitor)
        }
        fit()
        showWhenAttached()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { close() } else { showWhenAttached() }
    }

    override func layout() {
        super.layout()
        if popover.isShown {
            if popover.positioningRect != bounds { popover.positioningRect = bounds }
        } else { showWhenAttached() }
    }

    private func showWhenAttached() {
        guard contents != nil, !didShow, window?.isVisible == true, !bounds.isEmpty else { return }
        didShow = true
        popover.show(relativeTo:bounds, of:self, preferredEdge:isFlipped ? .minY : .maxY)
    }

    private func requestLayout(_ monitor: LinkMonitor?) {
        guard !resizing, let current = contents else { return }
        resizing = true
        DispatchQueue.main.async { [weak self, weak current, weak monitor] in
            guard let self, let current, self.contents === current else { return }
            self.resizing = false
            guard let monitor, !monitor.links.isEmpty || monitor.failure != nil else {
                self.close()
                return
            }
            self.fit()
        }
    }

    private func fit() {
        guard let host = contents else { return }
        let size = host.sizeThatFits(in: NSSize(width:375, height:1000))
        let target = NSSize(width:375, height:ceil(size.height))
        guard size.height > 0, size.height.isFinite, popover.contentSize != target else { return }
        host.preferredContentSize = target
        popover.contentSize = target
        if popover.isShown { popover.positioningRect = bounds }
    }

    func close() {
        guard contents != nil else { return }
        if popover.isShown { popover.close() }
        releaseContents()
    }

    func popoverDidShow(_ notification: Notification) {
        // The popover applies its own control metrics once attached to its window.
        requestLayout(contents?.rootView.monitor)
    }

    func popoverDidClose(_ notification: Notification) { releaseContents() }
    func popoverShouldDetach(_ popover: NSPopover) -> Bool { false }

    private func releaseContents() {
        observer = nil
        popover.delegate = nil
        popover.contentViewController = nil
        contents = nil
        resizing = false
        didShow = false
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }
}

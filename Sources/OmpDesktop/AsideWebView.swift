import AppKit
import CefKit
import SwiftUI

/// Keeps the aside page's Chromium surface clipped to the sidebar content,
/// so hiding or resizing the sidebar never exposes the native view.
final class AsideCanvasView: NSClipView {
    let browser: CefWindowedPageView

    init(page: CefPage) {
        browser = CefWindowedPageView(page: page)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        drawsBackground = false
        documentView = browser
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        NSRect(origin: .zero, size: proposedBounds.size)
    }
    var liveResize = false
    private var appliedSize = CGSize.zero
    private var resizeWork: DispatchWorkItem?

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsLayout = true }
    override func layout() {
        super.layout()
        let size = CGSize(width: bounds.width.rounded(.up), height: bounds.height.rounded(.up))
        guard size.width > 0, size.height > 0 else { return }
        if appliedSize == .zero {
            apply(size)
            return
        }
        guard size != appliedSize else {
            resizeWork?.cancel()
            resizeWork = nil
            return
        }
        // Coalesce divider updates; disclosure animations settle without repeated CEF resizes.
        if liveResize, resizeWork != nil { return }
        resizeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.resizeWork = nil
            self.apply(CGSize(width: self.bounds.width.rounded(.up), height: self.bounds.height.rounded(.up)))
        }
        resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (liveResize ? 1.0 / 60 : 0.09), execute: work)
    }
    private func apply(_ size: CGSize) {
        appliedSize = size
        let target = NSRect(origin: .zero, size: size)
        if browser.frame != target { browser.frame = target }
    }
    func stop() { resizeWork?.cancel(); browser.page = nil }
}

/// Hosts the aside page with the same windowed Chromium rendering as the
/// transcript, inside a clipping canvas.
struct AsideWebView: NSViewRepresentable {
    let controller: AsideController

    func makeNSView(context: Context) -> AsideCanvasView {
        let view = AsideCanvasView(page: controller.page)
        controller.canvas = view
        return view
    }

    func updateNSView(_ view: AsideCanvasView, context: Context) {
        if view.browser.page !== controller.page { view.browser.page = controller.page }
        view.browser.layer?.backgroundColor = NSColor.ompContentBackground.cgColor
    }

    static func dismantleNSView(_ view: AsideCanvasView, coordinator: ()) {
        view.stop()
    }
}

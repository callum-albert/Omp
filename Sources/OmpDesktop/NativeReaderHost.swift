import AppKit
import SwiftUI
import CefKit
import QuartzCore

struct NativeReaderHost: NSViewRepresentable {
    @ObservedObject var controller: ReaderController
    func makeNSView(context: Context) -> ReaderCanvasView { ReaderCanvasView(controller: controller) }
    func updateNSView(_ view: ReaderCanvasView, context: Context) {
        view.browser.layer?.backgroundColor = NSColor.ompContentBackground.cgColor
        let hidden = controller.showsWelcome
        if hidden {
            if !view.browser.isHidden { view.browser.isHidden = true; view.browser.alphaValue = 1 }
        } else if view.browser.isHidden {
            view.browser.alphaValue = 1
            view.browser.isHidden = false
        }
    }
    static func dismantleNSView(_ view: ReaderCanvasView, coordinator: ()) { view.stop() }
}

/// Keep Chromium's surface at window size; sidebar animations only clip it.
/// Layout the document once the visible rectangle settles, without stretching text.
final class ReaderCanvasView: NSClipView {
    let browser: CefWindowedPageView
    private weak var controller: ReaderController?
    var liveResize = false
    private var layoutWork: DispatchWorkItem?
    private(set) var publishedSize = CGSize.zero
    private var measuredSize = CGSize.zero
    override var isFlipped: Bool { true }
    init(controller: ReaderController) {
        self.controller = controller; browser = CefWindowedPageView(page: controller.page)
        super.init(frame: .zero)
        controller.canvas = self
        wantsLayer = true; layer?.masksToBounds = true
        drawsBackground = false; documentView = browser
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect { NSRect(origin: .zero, size: proposedBounds.size) }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsLayout = true }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsLayout = true }
    override func layout() {
        super.layout()
        let canvas = window?.contentView?.bounds.size ?? bounds.size
        let target = NSRect(origin: .zero, size: CGSize(width: max(canvas.width, bounds.width).rounded(.up), height: bounds.height.rounded(.up)))
        if browser.frame != target { browser.frame = target }
        let visible = CGSize(width: bounds.width.rounded(), height: bounds.height.rounded())
        guard visible.width > 0, visible.height > 0, visible != measuredSize else { return }
        measuredSize = visible
        if liveResize, layoutWork != nil { return }
        layoutWork?.cancel()
        layoutWork = nil
        guard visible != publishedSize else { return }
        if publishedSize == .zero { publish(visible); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.layoutWork = nil
            self.syncViewport()
        }
        layoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (liveResize ? 1.0 / 60 : 0.14), execute: work)
    }
    private func publish(_ size: CGSize) {
        publishedSize = size
        controller?.setViewport(width: size.width, height: size.height)
    }
    /// Re-emit the settled visible width even if no layout change happened, so a stale
    /// anticipation from another window can never leave the document stuck narrow.
    func syncViewport() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        publish(CGSize(width: bounds.width.rounded(), height: bounds.height.rounded()))
    }
    func stop() { layoutWork?.cancel(); browser.page = nil }
}

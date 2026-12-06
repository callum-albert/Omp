import AppKit
import SwiftUI

extension NSColor {
    // DSH design-platform.css: dark bg-base → neutral-bluish-950.
    static let ompContentBackground = NSColor(name: "OmpContentBackground") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 21 / 255, green: 21 / 255, blue: 23 / 255, alpha: 1)
            : .white
    }
}

private struct SidebarBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        apply(to: view)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        apply(to: view)
    }
    private func apply(to view: NSVisualEffectView) {
        // `.hudWindow` gives the crisp ~30pt Gaussian blur DeepSeek Harness and
        // System Settings use. `.sidebar` (macOS 26/27, SDK 27.2) paints an
        // ~84% opaque gray veil over the blur, which flattens the panel.
        if view.material != .hudWindow { view.material = .hudWindow }
        if view.blendingMode != .behindWindow { view.blendingMode = .behindWindow }
        if view.state != .active { view.state = .active }
        if view.isEmphasized { view.isEmphasized = false }
    }
}

struct SidebarMaterial: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let isDark = colorScheme == .dark
        let tint = isDark
            ? Color(red: 27 / 255, green: 27 / 255, blue: 28 / 255).opacity(reduceTransparency ? 0.90 : 0.26)
            : Color(red: 245 / 255, green: 247 / 255, blue: 250 / 255).opacity(reduceTransparency ? 0.90 : 0.20)
        let topWash = Color(red: 122 / 255, green: 155 / 255, blue: 240 / 255).opacity(isDark ? 0.08 : 0.10)
        let bottomWash = Color(red: 143 / 255, green: 137 / 255, blue: 184 / 255).opacity(isDark ? 0.07 : 0.09)
        ZStack {
            if !reduceTransparency {
                SidebarBackdrop()
            }
            tint
            if !reduceTransparency {
                LinearGradient(
                    stops: [
                        .init(color: topWash, location: 0),
                        .init(color: topWash.opacity(0), location: 0.35),
                        .init(color: bottomWash.opacity(0), location: 0.68),
                        .init(color: bottomWash, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .allowsHitTesting(false)
    }
}

struct MenuPanelShape: Shape {
    var notchX: CGFloat? = nil
    var radius: CGFloat = 14
    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: radius, style: .continuous)
        guard let x = notchX else { return path }
        let cx = min(max(x, radius + 12), rect.width - radius - 12)
        path.move(to: CGPoint(x: cx - 8, y: rect.maxY - 1))
        path.addLine(to: CGPoint(x: cx, y: rect.maxY + 7))
        path.addLine(to: CGPoint(x: cx + 8, y: rect.maxY - 1))
        path.closeSubpath()
        return path
    }
}

struct ComposerPanelChrome: ViewModifier {
    var radius: CGFloat = 14
    var notchX: CGFloat? = nil
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        let surface = colorScheme == .dark ? Color(white: 0.16) : Color(white: 0.985)
        let border = colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
        content
            .background(MenuPanelShape(notchX: notchX, radius: radius).fill(surface).shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 18, y: 6))
            .overlay(MenuPanelShape(notchX: notchX, radius: radius).stroke(border, lineWidth: 0.8))
    }
}
extension View {
    func composerPanelChrome(radius: CGFloat = 14, notchX: CGFloat? = nil) -> some View { modifier(ComposerPanelChrome(radius: radius, notchX: notchX)) }
    @ViewBuilder func floatingSurface(radius: CGFloat = 18) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
        }
    }
}

@MainActor final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    func show(_ model: AppModel) {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Omp 设置"; window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
        window.backgroundColor = .textBackgroundColor
        window.minSize = NSSize(width: 820, height: 620)
        window.contentView = NSHostingView(rootView: PreferencesView(model: model))
        window.center(); window.setFrameAutosaveName("Omp.settings")
        self.window = window; window.makeKeyAndOrderFront(nil)
    }
}

/// A window-scoped key handler also works when the disabled composer retains focus.
struct ApprovalReturnKey: NSViewRepresentable {
    let action: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.action = action
        if context.coordinator.monitor == nil {
            context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view, weak coordinator = context.coordinator] event in
                guard let window = view?.window, event.window === window, NSApp.keyWindow === window,
                      [36, 76].contains(event.keyCode), !event.isARepeat,
                      event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty else { return event }
                if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
                coordinator?.action?(); return nil
            }
        }
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }; coordinator.monitor = nil
    }
    final class Coordinator {
        var monitor: Any?
        var action: (() -> Void)?
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

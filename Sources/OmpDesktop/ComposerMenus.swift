import SwiftUI
import OmpCore

enum ComposerMenu: Hashable { case model, permission }

let approvalModes: [(String, String, String)] = [
    ("", "沿用 Omp", "使用本机配置中的权限策略"),
    ("always-ask", "每次询问", "自动允许读取；写入与执行前询问"),
    ("always-ask-cached", "询问并记住", "首次读写目标询问，授权范围由 Omp 管理"),
    ("write", "允许修改", "自动允许读写；执行命令前询问"),
    ("yolo", "完全访问", "自动允许工具操作，仍遵守显式工具规则")
]

struct ComposerAnchorsKey: PreferenceKey {
    static var defaultValue: [ComposerMenu: CGRect] = [:]
    static func reduce(value: inout [ComposerMenu: CGRect], nextValue: () -> [ComposerMenu: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private final class MenuFrameBox { var rect: CGRect = .zero }

struct ComposerInputAnchorKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Floating command catalog: the same root-overlay layer as the model/permission
/// panels, so it never changes the transcript or composer height.
struct CommandSuggestionLayer: View {
    let suggestions: [JSON]
    @Binding var selected: Int
    let anchor: CGRect
    let choose: (JSON) -> Void
    let dismiss: () -> Void
    @ViewState private var panelHeight: CGFloat = 0
    @ViewState private var frameBox = MenuFrameBox()
    @ViewState private var monitor: Any?
    private let rowHeight: CGFloat = 42

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let fallback = CGRect(x: geo.size.width / 2, y: geo.size.height - 130, width: min(560, geo.size.width - 32), height: 80)
            let box = anchor.width > 0 ? anchor : fallback
            let width = max(320, min(box.width, geo.size.width - 24))
            let x = max(width / 2 + 8, min(geo.size.width - width / 2 - 8, box.midX - origin.x))
            let bottomY = box.minY - origin.y - 8
            let maxHeight = min(CGFloat(suggestions.count) * rowHeight + 10, max(60, bottomY - 12))
            panel(width: width, height: min(CGFloat(suggestions.count) * rowHeight + 10, maxHeight))
                .frame(width: width)
                .background(GeometryReader { p in
                    Color.clear
                        .onAppear { panelHeight = p.size.height; frameBox.rect = p.frame(in: .global) }
                        .onChange(of: p.size.height) { _, h in panelHeight = h; frameBox.rect = p.frame(in: .global) }
                })
                .position(x: x, y: max(panelHeight / 2 + 10, bottomY - panelHeight / 2))
        }
        .ignoresSafeArea()
        .transition(.opacity)
        .onAppear {
            installMonitor()
            if selected >= suggestions.count { selected = max(0, suggestions.count - 1) }
        }
        .onChange(of: panelHeight) { _, _ in installMonitor() }
        .onChange(of: suggestions.count) { _, count in
            if selected >= count { selected = max(0, count - 1) }
        }
        .onDisappear { removeMonitor() }
    }

    private func panel(width: CGFloat, height: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.offset) { index, command in
                        HStack(spacing: 10) {
                            Text("/" + command["name"].text).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            Text(command["description"].text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 8)
                            if index == selected { Text("⇥ / ↵").font(.system(size: 10)).foregroundStyle(.tertiary) }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: rowHeight)
                        .contentShape(Rectangle())
                        .background(index == selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .onTapGesture { choose(command) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("/" + command["name"].text)
                        .accessibilityAction { choose(command) }
                        .id(index)
                    }
                }.padding(5)
            }
            .frame(width: width, height: height)
            .onChange(of: selected) { _, index in
                withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(index, anchor: .center) }
            }
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
        }
        .composerPanelChrome(radius: 14)
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 { dismiss(); return nil }
                return event
            }
            let screen = event.window?.contentView.map { NSPoint(x: event.locationInWindow.x, y: $0.bounds.height - event.locationInWindow.y) } ?? .zero
            if frameBox.rect.insetBy(dx: -8, dy: -8).contains(screen) { return event }
            dismiss()
            return event
        }
    }
    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }
}

/// Custom composer menus drawn above the input instead of a system popover,
/// so their surface, radius, and shadow match the rest of the app.
struct ComposerMenuLayer: View {
    @ObservedObject var model: AppModel
    let menu: ComposerMenu
    let anchors: [ComposerMenu: CGRect]
    var dismiss: () -> Void
    @ViewState private var panelHeight: CGFloat = 260
    @ViewState private var frameBox = MenuFrameBox()
    @ViewState private var monitor: Any?
    private let panelWidth: CGFloat = 320
    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let anchor = anchors[menu]
            let ax = anchor.map { $0.midX - origin.x } ?? geo.size.width / 2
            let x = max(panelWidth / 2 + 10, min(geo.size.width - panelWidth / 2 - 10, ax))
            let bottomY = anchor.map { $0.minY - origin.y - 10 } ?? geo.size.height - 136
            let notch = anchor.map { max(20, min(panelWidth - 20, $0.midX - origin.x - (x - panelWidth / 2))) }
            ZStack {
                Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { dismiss() }
                panel
                    .fixedSize()
                    .composerPanelChrome(notchX: notch)
                    .background(GeometryReader { p in
                        Color.clear
                            .onAppear { panelHeight = p.size.height; frameBox.rect = p.frame(in: .global) }
                            .onChange(of: p.size.height) { _, h in panelHeight = h; frameBox.rect = p.frame(in: .global) }
                    })
                    .position(x: x, y: max(panelHeight / 2 + 10, bottomY - panelHeight / 2))
            }
        }
        .ignoresSafeArea()
        .transition(.opacity)
        .onAppear { installMonitor() }
        .onChange(of: panelHeight) { _, _ in installMonitor() }
        .onDisappear { removeMonitor() }
    }
    @ViewBuilder private var panel: some View {
        switch menu {
        case .model: ModelOptionsPanel(model: model, dismiss: dismiss)
        case .permission: PermissionPickerPanel(model: model, dismiss: dismiss)
        }
    }
    /// The CEF surface can swallow the backdrop's clicks, so close on the first
    /// click outside the panel (and on Escape) at the AppKit event level.
    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 { dismiss(); return nil }
                return event
            }
            let screen = event.window?.contentView.map { NSPoint(x: event.locationInWindow.x, y: $0.bounds.height - event.locationInWindow.y) } ?? .zero
            if frameBox.rect.insetBy(dx: -8, dy: -8).contains(screen) { return event }
            dismiss()
            return event
        }
    }
    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }
}

struct PermissionPickerPanel: View {
    @ObservedObject var model: AppModel
    var dismiss: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("工具权限").font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 8).padding(.bottom, 4)
            ForEach(approvalModes, id: \.0) { mode in
                Button {
                    dismiss()
                    Task { await model.setApprovalMode(mode.0) }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: symbol(mode.0)).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 17)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.1).font(.system(size: 12.5, weight: .medium))
                            Text(mode.2).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if mode.0 == model.approvalMode { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor) }
                    }.padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Divider().padding(.horizontal, 8).padding(.vertical, 3)
            Text("通过 Omp 原生启动参数切换，自动保存并续接当前会话；仅作用于本次连接。").font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 8)
        }
        .padding(.vertical, 10).padding(.horizontal, 4)
        .frame(width: 320)
    }
    private func symbol(_ mode: String) -> String {
        switch mode {
        case "always-ask": return "questionmark.circle"
        case "always-ask-cached": return "checkmark.shield"
        case "write": return "square.and.pencil"
        case "yolo": return "exclamationmark.shield"
        default: return "arrow.triangle.2.circlepath"
        }
    }
}

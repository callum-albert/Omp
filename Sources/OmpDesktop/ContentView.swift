import AppKit
import SwiftUI
import CefSwiftUI
import CefKit
import OmpCore

typealias ViewState = SwiftUI.State

private struct SidebarSection: Identifiable, Equatable {
    let path: String
    let sessions: [SavedSession]
    var id: String { path }
}

private enum SidebarRow: Identifiable, Equatable {
    case workspace(SidebarSection)
    case session(SavedSession)
    var id: String {
        switch self {
        case .workspace(let section): return "workspace:" + section.path
        case .session(let session): return "session:" + session.id
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var sidebarVisible = true
    @ViewState private var finding = false
    @ViewState private var findText = ""
    @ViewState private var deleting: SavedSession?
    @ViewState private var clearing: SavedSession?
    @ViewState private var renaming: SavedSession?
    @ViewState private var renameText = ""
    @ViewState private var composerMenu: ComposerMenu?
    @ViewState private var composerAnchors: [ComposerMenu: CGRect] = [:]
    @ViewState private var composerInputAnchor: CGRect = .zero
    @ViewState private var leftSidebarWidth = 270.0
    @ViewState private var rightSidebarWidth = 380.0
    @ViewState private var secondSidebarWidth = 380.0
    @ViewState private var dragLeftBase: Double?
    @ViewState private var dragRightBase: Double?
    @ViewState private var dragRight2Base: Double?
    @ViewState private var hoveringDivider: String?

    var body: some View { interacting }

    private var observing: some View {
        mainLayout
            .onReceive(NotificationCenter.default.publisher(for: .ompToggleSidebar)) { _ in sidebarVisible.toggle() }
            .onReceive(NotificationCenter.default.publisher(for: .ompFind)) { _ in finding.toggle() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshAfterActivation() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in model.suspendWarmProcesses() }
            .onChange(of: sidebarVisible) { _, visible in
                if visible { refreshAfterActivation() }
                updateViewportForSidebarToggle()
            }
            .onAppear { prepareInitialState() }
    }

    private var observingSettings: some View {
        observing
            .task { await watchDevResources() }
            .onChange(of: model.showingSettings) { _, showing in
                if showing { SettingsWindow.shared.show(model); model.showingSettings = false }
            }
            .onChange(of: colorScheme) { _, _ in updateAppearance() }
            .onChange(of: model.preferences) { _, _ in updateAppearance() }
            .onChange(of: model.hideThinking) { _, _ in updateAppearance() }
            .onChange(of: model.toolActivity) { _, _ in updateAppearance() }
            .onChange(of: model.showingInspector) { _, _ in updateViewportForSidebarToggle() }
            .onReceive(model.reader.$isReady) { ready in if ready { updateAppearance() } }
    }

    private var observingDrop: some View {
        observingSettings.dropDestination(for: URL.self) { urls, _ in handleDrop(urls) }
    }

    private func refreshAfterActivation() { Task { await model.refreshSessions() } }

    private func prepareInitialState() {
        if let value = UserDefaults.standard.object(forKey: "desktop.sidebarWidth") as? Double, value >= 190 { leftSidebarWidth = value }
        if let value = UserDefaults.standard.object(forKey: "desktop.inspectorWidth") as? Double, value >= 260 { rightSidebarWidth = value }
        if let value = UserDefaults.standard.object(forKey: "desktop.inspector2Width") as? Double, value >= 240 { secondSidebarWidth = value }
    }

    private func handleDrop(_ urls: [URL]) -> Bool {
        Task { @MainActor in await model.attachFiles(urls) }
        return true
    }

    private var interacting: some View {
        observingDrop
            .alert("重命名会话", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("会话名称", text: $renameText)
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") { if let session = renaming { Task { await model.renameSession(session, name: renameText) } }; renaming = nil }
            }
            .alert("删除会话", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("移到废纸篓", role: .destructive) {
                    if let session = deleting { Task { await model.deleteSession(session) } }
                    deleting = nil
                }
                Button("交给 CLI 删除") {
                    if let session = deleting { Task { await model.restore(session); if model.sessionID == session.id { await model.releaseToCLI(); model.notice = "续接命令已复制。在终端续接后输入 /delete，由 Omp 删除此会话。" } } }
                    deleting = nil
                }
                Button("取消", role: .cancel) { deleting = nil }
            } message: { Text("移到废纸篓后可从「废纸篓」恢复，会话的子智能体记录会一并移走。也可以交给 CLI，在终端续接后输入 /delete。若只想隐藏列表，可使用归档。") }
            .confirmationDialog("清空此会话的上下文？原始记录由 Omp 保留，此操作会添加重置边界。", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } })) {
                Button("清空上下文", role: .destructive) { if let session = clearing { Task { await model.clearSession(session) } }; clearing = nil }
            }
            .task { await model.start() }
    }

    private var mainLayout: some View {
        GeometryReader { geo in
            let total = geo.size.width
            let railWidth: CGFloat = 6
            let secondOn = model.showingInspector && model.secondInspector
            let rails = (model.showingInspector ? railWidth : 0) + (secondOn ? railWidth : 0)
            let available = max(320, total - (sidebarVisible ? CGFloat(leftSidebarWidth) : 0) - rails - 320)
            let maxFirst = max(260, available - (secondOn ? 240 : 0))
            let expandedRightW = min(max(CGFloat(rightSidebarWidth), 260), maxFirst)
            let maxSecond = max(240, available - expandedRightW)
            let expandedSecondW = min(max(CGFloat(secondSidebarWidth), 240), maxSecond)
            let usedRight = (model.showingInspector ? expandedRightW + railWidth : 0) + (secondOn ? expandedSecondW + railWidth : 0)
            let maxLeft = max(190, total - usedRight - 320)
            let expandedLeftW = min(max(CGFloat(leftSidebarWidth), 190), maxLeft)
            let leftW = sidebarVisible ? expandedLeftW : 0
            let rightW = model.showingInspector ? expandedRightW : 0
            let secondW = secondOn ? expandedSecondW : 0

            Group {
                if let fullscreen = model.fullscreenInspector, model.showingInspector {
                    fullscreenPane(fullscreen)
                } else {
                    HStack(spacing: 0) {
                        SidebarPanelView(
                            sidebar: model.sidebar,
                            model: model,
                            renaming: $renaming,
                            renameText: $renameText,
                            deleting: $deleting,
                            clearing: $clearing
                        )
                            .frame(width: expandedLeftW, alignment: .leading)
                            .frame(width: leftW, alignment: .trailing)
                            .overlay(alignment: .topTrailing) {
                                if sidebarVisible { sidebarToggle.padding(.trailing, 8).frame(height: 32) }
                            }
                            .clipped()
                            .allowsHitTesting(sidebarVisible)
                            .accessibilityHidden(!sidebarVisible)
                            .overlay(alignment: .trailing) {
                                if sidebarVisible { sidebarDivider(isLeft: true, maxWidth: maxLeft) }
                            }
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 44)
                            if let error = model.error { banner(error, isError: true) { model.error = nil } }
                            if let notice = model.notice { banner(notice, isError: false) { model.notice = nil; model.noticeURL = nil } }
                            if finding {
                                HStack {
                                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                                    TextField("在会话中查找", text: $findText).textFieldStyle(.plain)
                                        .onChange(of: findText) { _, text in model.reader.find(text) }
                                        .onSubmit { model.reader.find(findText) }
                                    Button { finding = false; findText = ""; model.reader.find("") } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                                }.padding(12).background(.quaternary.opacity(0.3))
                            }
                            ReaderView(controller: model.reader)
                                .frame(minWidth: 320, minHeight: 220)
                            ComposerView(model: model, composer: model.composer, menu: $composerMenu)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .ompContentBackground))
                        rightResizeRail(maxWidth: maxFirst)
                            .frame(width: model.showingInspector ? railWidth : 0)
                            .clipped()
                            .allowsHitTesting(model.showingInspector)
                            .accessibilityHidden(!model.showingInspector)
                        RightSidebar(model: model, btw: model.btw, aside: model.aside, pane: 1)
                        .background(Color(nsColor: .ompContentBackground))
                        .frame(width: expandedRightW, alignment: .trailing)
                        .frame(width: rightW, alignment: .leading)
                        .clipped()
                        .allowsHitTesting(model.showingInspector)
                        .accessibilityHidden(!model.showingInspector)
                        Group {
                            rightResizeRail(maxWidth: maxSecond, second: true)
                                .frame(width: secondOn ? railWidth : 0)
                                .clipped()
                                .allowsHitTesting(secondOn)
                            RightSidebar(model: model, btw: model.btw, aside: model.aside2, pane: 2)
                            .background(Color(nsColor: .ompContentBackground))
                            .frame(width: expandedSecondW, alignment: .trailing)
                            .frame(width: secondW, alignment: .leading)
                            .clipped()
                            .allowsHitTesting(secondOn)
                        }
                        .accessibilityHidden(!secondOn)
                    }
                    .overlay(alignment: .topLeading) {
                        if !sidebarVisible { sidebarToggle.padding(.leading, 70).frame(height: 32) }
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: sidebarVisible)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.showingInspector)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.secondInspector)
            .overlay(alignment: .topTrailing) {
                rightToolbar.padding(.trailing, 10).frame(height: 32)
            }
            .frame(minWidth: 1000, minHeight: 590)
            .onPreferenceChange(ComposerAnchorsKey.self) { composerAnchors = $0 }
            .onPreferenceChange(ComposerInputAnchorKey.self) { composerInputAnchor = $0 }
            .overlay {
                if let composerMenu {
                    ComposerMenuLayer(model: model, menu: composerMenu, anchors: composerAnchors, dismiss: { self.composerMenu = nil })
                } else {
                    CommandSuggestionsOverlay(model: model, composer: model.composer, anchor: composerInputAnchor, choose: { command in
                        model.composer.draft = "/" + command["name"].text + " "
                        model.composer.commandIndex = 0
                        model.composer.dismissedQuery = nil
                    })
                }
            }
            .ignoresSafeArea(.container, edges: .top)
        }
    }

    @ViewBuilder private func fullscreenPane(_ pane: Int) -> some View {
        Group {
            if pane == 1 {
                RightSidebar(model: model, btw: model.btw, aside: model.aside, pane: 1)
            } else {
                RightSidebar(model: model, btw: model.btw, aside: model.aside2, pane: 2)
            }
        }
        .background(Color(nsColor: .ompContentBackground))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sidebarDivider(isLeft: Bool, maxWidth: CGFloat) -> some View {
        let hovered = hoveringDivider == (isLeft ? "left" : "right")
        return ZStack(alignment: isLeft ? .trailing : .leading) {
            Color.clear
            Rectangle()
                .fill(hovered ? Color.accentColor.opacity(0.55) : Color(nsColor: .separatorColor))
                .frame(width: hovered ? 2 : 1)
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
        .frame(width: 6)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveringDivider = isLeft ? "left" : "right"
                NSCursor.resizeLeftRight.set()
            } else if hoveringDivider == (isLeft ? "left" : "right") {
                hoveringDivider = nil
                NSCursor.arrow.set()
            }
        }
        .gesture(resizeGesture(isLeft: isLeft, maxWidth: maxWidth))
        .help("拖动调整侧栏宽度")
    }

    private func rightResizeRail(maxWidth: CGFloat, second: Bool = false) -> some View {
        let key = second ? "right2" : "right"
        let hovered = hoveringDivider == key
        return ZStack(alignment: .leading) {
            Color(nsColor: .ompContentBackground)
            Rectangle()
                .fill(hovered ? Color.accentColor.opacity(0.55) : Color(nsColor: .separatorColor))
                .frame(width: hovered ? 2 : 1)
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveringDivider = key
                NSCursor.resizeLeftRight.set()
            } else if hoveringDivider == key {
                hoveringDivider = nil
                NSCursor.arrow.set()
            }
        }
        .gesture(resizeGesture(isLeft: false, maxWidth: maxWidth, second: second))
        .help(second ? "拖动调整第二个右侧栏宽度" : "拖动调整右侧栏宽度")
    }

    private func resizeGesture(isLeft: Bool, maxWidth: CGFloat, second: Bool = false) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                model.reader.canvas?.liveResize = true
                model.aside.canvas?.liveResize = true
                model.aside2.canvas?.liveResize = true
                if isLeft {
                    if dragLeftBase == nil { dragLeftBase = min(leftSidebarWidth, Double(maxWidth)) }
                    let base = dragLeftBase ?? leftSidebarWidth
                    leftSidebarWidth = min(max(base + Double(value.translation.width), 190), Double(maxWidth))
                } else if second {
                    if dragRight2Base == nil { dragRight2Base = min(secondSidebarWidth, Double(maxWidth)) }
                    let base = dragRight2Base ?? secondSidebarWidth
                    secondSidebarWidth = min(max(base - Double(value.translation.width), 240), Double(maxWidth))
                } else {
                    if dragRightBase == nil { dragRightBase = min(rightSidebarWidth, Double(maxWidth)) }
                    let base = dragRightBase ?? rightSidebarWidth
                    rightSidebarWidth = min(max(base - Double(value.translation.width), 260), Double(maxWidth))
                }
            }
            .onEnded { _ in
                model.reader.canvas?.liveResize = false
                model.reader.canvas?.syncViewport()
                model.aside.canvas?.liveResize = false
                model.aside2.canvas?.liveResize = false
                if isLeft { dragLeftBase = nil } else if second { dragRight2Base = nil } else { dragRightBase = nil }
                UserDefaults.standard.set(leftSidebarWidth, forKey: "desktop.sidebarWidth")
                UserDefaults.standard.set(rightSidebarWidth, forKey: "desktop.inspectorWidth")
                UserDefaults.standard.set(secondSidebarWidth, forKey: "desktop.inspector2Width")
            }
    }

    /// UI-only hot reload: when launched with `--dev-resources <dir>`, poll those files and
    /// refresh the CEF page in place so CSS/JS edits show up without a build.
    private func watchDevResources() async {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--dev-resources"), index + 1 < args.count else { return }
        let directory = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        var stamp = Self.resourceStamp(directory)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 350_000_000)
            let next = Self.resourceStamp(directory)
            if next != stamp { stamp = next; model.reader.reload(); model.aside.reload(); model.aside2.reload() }
        }
    }
    private static func resourceStamp(_ directory: URL) -> String {
        ["index.html", "reader.css", "reader.js", "math-config.js", "aside.html", "aside.css", "aside.js", "highlight-client.js", "highlight-worker.js"].compactMap { name in
            (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.modificationDate] as? Date).flatMap { $0.description }
        }.joined(separator: "|")
    }
    private func updateAppearance() {
        let dark = model.preferences.appearance == "dark" || model.preferences.appearance == "system" && colorScheme == .dark
        model.reader.setAppearance(dark: dark, fontSize: model.preferences.fontSize, width: model.preferences.limitReaderWidth ? model.preferences.readerWidth : 0, padding: model.preferences.readerPadding, showThinking: !model.hideThinking, toolActivity: model.toolActivity, hideProgress: model.preferences.hideProgressMessages, sidebarWidth: 0)
        model.aside.setAppearance(dark: dark, fontSize: model.preferences.fontSize)
        model.aside2.setAppearance(dark: dark, fontSize: model.preferences.fontSize)
    }

    private func updateViewportForSidebarToggle() {
        if model.fullscreenInspector != nil { return }
        if let window = model.reader.canvas?.window ?? NSApp.windows.first(where: { $0.frameAutosaveName == "Omp.main" }), let width = window.contentView?.bounds.width {
            let left = sidebarVisible ? leftSidebarWidth : 0
            let right = model.showingInspector ? rightSidebarWidth + 6 : 0
            let second = model.showingInspector && model.secondInspector ? secondSidebarWidth + 6 : 0
            let center = width - left - right - second
            model.reader.anticipateViewportWidth(Double(max(320, center.rounded())))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak model] in model?.reader.canvas?.syncViewport() }
        }
    }

    private var sidebarToggle: some View {
        Button { sidebarVisible.toggle() } label: { Image(systemName: "sidebar.left").font(.system(size: 15)).frame(width: 28, height: 28) }.buttonStyle(.plain).foregroundStyle(.secondary).help("显示或隐藏侧栏 ⌘B").accessibilityIdentifier("sidebar.left.toggle")
    }
    private var rightToolbar: some View {
        HStack(spacing: 2) {
            if model.showingInspector {
                Button { model.toggleSecondInspector() } label: {
                    SplitGlyph().frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("拆分右侧栏")
                .accessibilityIdentifier("sidebar.split.toggle")
                Button { model.toggleFullscreen(pane: model.fullscreenInspector ?? (model.secondInspector ? 2 : 1)) } label: {
                    FullscreenGlyph().frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("右侧栏全屏")
                .accessibilityIdentifier("sidebar.full.toggle")
            }
            Button { model.showingInspector.toggle() } label: {
                Image(systemName: "sidebar.right").font(.system(size: 15)).frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("工作区文件与顺便问")
            .accessibilityIdentifier("sidebar.right.toggle")
        }
    }
    private func banner(_ text: String, isError: Bool, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: isError ? "exclamationmark.circle" : "info.circle").foregroundStyle(isError ? Color.orange : Color.accentColor)
            Text(text).font(.system(size: 11)).textSelection(.enabled).lineLimit(6).frame(maxWidth: .infinity, alignment: .leading)
            if !isError, let url = model.noticeURL { Button("在浏览器中继续") { ReaderController.openExternal(url) }.font(.caption) }
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.plain).foregroundStyle(.secondary)
        }.padding(12).background(isError ? Color.orange.opacity(0.08) : Color.accentColor.opacity(0.06))
    }
}

private struct SplitGlyph: View {
    var body: some View {
        Canvas { context, size in
            let s = size.width / 24
            let rect = CGRect(x: 4 * s, y: 5 * s, width: 16 * s, height: 14 * s)
            context.stroke(Path(roundedRect: rect, cornerRadius: 2 * s), with: .color(.secondary), lineWidth: 1.15)
            var divider = Path()
            divider.move(to: CGPoint(x: 12 * s, y: 5 * s))
            divider.addLine(to: CGPoint(x: 12 * s, y: 19 * s))
            context.stroke(divider, with: .color(.secondary), lineWidth: 1.15)
        }
        .frame(width: 16, height: 16)
    }
}

private struct FullscreenGlyph: View {
    var body: some View {
        Canvas { context, size in
            let s = size.width / 24
            var path = Path()
            path.move(to: CGPoint(x: 9 * s, y: 4 * s)); path.addLine(to: CGPoint(x: 4 * s, y: 4 * s)); path.addLine(to: CGPoint(x: 4 * s, y: 9 * s))
            path.move(to: CGPoint(x: 15 * s, y: 4 * s)); path.addLine(to: CGPoint(x: 20 * s, y: 4 * s)); path.addLine(to: CGPoint(x: 20 * s, y: 9 * s))
            path.move(to: CGPoint(x: 9 * s, y: 20 * s)); path.addLine(to: CGPoint(x: 4 * s, y: 20 * s)); path.addLine(to: CGPoint(x: 4 * s, y: 15 * s))
            path.move(to: CGPoint(x: 15 * s, y: 20 * s)); path.addLine(to: CGPoint(x: 20 * s, y: 20 * s)); path.addLine(to: CGPoint(x: 20 * s, y: 15 * s))
            context.stroke(path, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 16, height: 16)
    }
}

/// Isolated sidebar view observing ONLY `SidebarStore` so streaming tokens,
/// composer keystrokes, model/thinking updates, and inspector changes never redraw it.
private struct SidebarPanelView: View {
    @ObservedObject var sidebar: SidebarStore
    let model: AppModel
    @Binding var renaming: SavedSession?
    @Binding var renameText: String
    @Binding var deleting: SavedSession?
    @Binding var clearing: SavedSession?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var sessionSearch = ""
    @ViewState private var expanded: Set<String> = []
    @ViewState private var sidebarRows: [SidebarRow] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 44)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                BrandMark(size: 27, tracking: -0.8)
                Spacer(minLength: 0)
            }.padding(.top, 20).padding(.bottom, 22)
            Button { Task { await model.newSession() } } label: {
                HStack { Image(systemName: "square.and.pencil"); Text("新建会话"); Spacer(); Text("⌘N").font(.caption).foregroundStyle(.secondary) }
                    .padding(.horizontal, 13).padding(.vertical, 11)
                    .background(colorScheme == .dark ? Color.white.opacity(0.15) : Color.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }.buttonStyle(.plain).padding(.horizontal, 14).disabled(sidebar.project.isEmpty)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.caption)
                TextField("搜索会话", text: $sessionSearch).textFieldStyle(.plain).font(.system(size: 12))
            }.foregroundStyle(.secondary).padding(10).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8)).padding(14)
            HStack {
                Text("工作区").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary)
                Spacer()
                Button(action: model.chooseProject) { Image(systemName: "folder.badge.plus") }.buttonStyle(.plain).help("添加工作目录")
            }.padding(.horizontal, 23).padding(.bottom, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(sidebarRows) { row in
                        switch row {
                        case .workspace(let section): workspaceHeader(section)
                        case .session(let session): sessionRow(session)
                        }
                    }
                    if sidebar.sessionsLoaded && sidebarRows.count <= 1 && sidebar.sessions.isEmpty && sidebar.project.isEmpty {
                        Text("打开项目后，原有会话会显示在这里。")
                            .font(.system(size: 11)).foregroundStyle(.tertiary).lineSpacing(5).padding(12)
                    }
                }.padding(.horizontal, 12)
            }
            Spacer(minLength: 0)
        }
        .background(SidebarMaterial().ignoresSafeArea())
        .onAppear {
            if !sidebar.project.isEmpty { expanded.insert(sidebar.project) }
            rebuildSidebarSections()
        }
        .onChange(of: sidebar.project) { _, path in
            if !path.isEmpty { expanded.insert(path) }
            rebuildSidebarSections()
        }
        .onChange(of: sidebar.sessions) { _, _ in rebuildSidebarSections() }
        .onChange(of: sidebar.pinned) { _, _ in rebuildSidebarSections() }
        .onChange(of: sidebar.archived) { _, _ in rebuildSidebarSections() }
        .onChange(of: sidebar.archivedProjects) { _, _ in rebuildSidebarSections() }
        .onChange(of: sidebar.hiddenProjects) { _, _ in rebuildSidebarSections() }
        .onChange(of: sessionSearch) { _, _ in rebuildSidebarSections() }
        .onChange(of: expanded) { _, _ in rebuildSidebarSections() }
    }

    private func rebuildSidebarSections() {
        let query = sessionSearch
        var grouped: [String: [SavedSession]] = [:]
        for session in sidebar.sessions where !sidebar.archived.contains(session.id) {
            if !query.isEmpty, !session.title.localizedCaseInsensitiveContains(query) { continue }
            grouped[session.cwd, default: []].append(session)
        }
        var rows: [SidebarRow] = []
        for path in sidebar.workspaces {
            let sessions = grouped[path] ?? []
            var pinned: [SavedSession] = [], rest: [SavedSession] = []
            for session in sessions {
                if sidebar.pinned.contains(session.id) { pinned.append(session) } else { rest.append(session) }
            }
            let section = SidebarSection(path: path, sessions: pinned + rest)
            rows.append(.workspace(section))
            if expanded.contains(path) || !query.isEmpty { rows.append(contentsOf: section.sessions.map(SidebarRow.session)) }
        }
        if rows != sidebarRows { sidebarRows = rows }
    }

    private func workspaceHeader(_ section: SidebarSection) -> some View {
        let path = section.path
        return HStack(spacing: 8) {
            Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { if !expanded.insert(path).inserted { expanded.remove(path) } } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(expanded.contains(path) ? 90 : 0)).frame(width: 12)
                    Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "folder").font(.system(size: 13, weight: path == sidebar.project ? .semibold : .regular)).foregroundStyle(path == sidebar.project ? Color.accentColor : Color.primary).lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Spacer(minLength: 0)
            Text(sidebar.sessionsLoaded ? "\(section.sessions.count)" : "…").font(.system(size: 10)).foregroundStyle(.tertiary)
        }.padding(.horizontal, 10).padding(.vertical, 9).padding(.top, 4).help(path)
        .contextMenu {
            Button("在此目录新建会话") { Task { if path == sidebar.project { await model.newSession() } else { await model.openProject(path) } } }
            Button("在 Finder 中打开") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            Button("复制目录路径") { copy(path) }
            Divider()
            Button("归档工作目录及其会话") { sidebar.archiveWorkspace(path) }
            Button("从侧栏移除") { sidebar.hideWorkspace(path) }.disabled(path == sidebar.project)
        }
    }

    private func sessionRow(_ session: SavedSession) -> some View {
        let selectedID = sidebar.pendingSessionID ?? sidebar.activeSessionID
        let isBusy = model.isSessionBusy(session.id)
        let pendingUI = sidebar.runtimePendingUI[session.id] ?? 0
        let hasAlert = model.isSessionAlert(session.id)
        return HStack(spacing: 6) {
            if sidebar.pinned.contains(session.id) { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.secondary) }
            Text(session.title).font(.system(size: 12)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
            Spacer(minLength: 2)
            if isBusy { ProgressView().controlSize(.small).scaleEffect(0.75) }
            if pendingUI > 0 {
                Text("\(pendingUI)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Color.orange, in: Capsule())
            }
            if hasAlert { Circle().fill(Color.orange).frame(width: 6, height: 6) }
            Text(Self.relativeDate(session.modified)).font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
            Menu { sessionActions(session) } label: { Image(systemName: "ellipsis").font(.system(size: 10)) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("会话操作")
        }
        .padding(.leading, 29).padding(.trailing, 10).padding(.vertical, 10)
        .background(session.id == selectedID ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle()).onTapGesture { Task { await model.restore(session) } }
        .contextMenu { sessionActions(session) }.help(session.title)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private func sessionActions(_ session: SavedSession) -> some View {
        Button(sidebar.pinned.contains(session.id) ? "取消置顶" : "置顶会话", systemImage: "pin") { sidebar.togglePin(session.id) }
        Button("重命名", systemImage: "square.and.pencil") { renameText = session.title; renaming = session }.disabled(!model.canChangeSession)
        Button("分叉会话", systemImage: "arrow.triangle.branch") { Task { await model.forkSession(session) } }.disabled(!model.canChangeSession)
        Divider()
        Button("复制 Session ID", systemImage: "doc.on.doc") { copy(session.id) }
        Button("在 Finder 中显示", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.path)]) }
        Button("导出 Markdown…", systemImage: "square.and.arrow.up") { Task { await model.restore(session); if model.sessionID == session.id { model.exportMarkdown() } } }.disabled(!model.canChangeSession)
        Button("交给 CLI 继续", systemImage: "terminal") { Task { await model.restore(session); if model.sessionID == session.id { await model.releaseToCLI() } } }.disabled(!model.canChangeSession)
        Button("删除会话…", systemImage: "trash") { deleting = session }
        Button("清空上下文…", systemImage: "eraser") { clearing = session }.disabled(!model.canChangeSession)
        Divider()
        Button(sidebar.archived.contains(session.id) ? "取消归档" : "归档会话", systemImage: "archivebox") { sidebar.toggleArchive(session.id) }
    }

    static func relativeDate(_ date: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return "刚刚" }; if minutes < 60 { return "\(minutes) 分钟" }
        if minutes < 1440 { return "\(minutes / 60) 小时" }
        if minutes < 10080 { return "\(minutes / 1440) 天" }
        return date.formatted(.dateTime.month().day())
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
}

struct ReaderView: View {
    @ObservedObject var controller: ReaderController
    var body: some View {
        VStack(spacing: 0) {
            if let error = controller.loadError {
                HStack { Text(error).font(.caption); Spacer(); Button("重新载入", action: controller.reload) }.padding(12).background(.orange.opacity(0.1))
            }
            ZStack {
                NativeReaderHost(controller: controller)
                if controller.showsWelcome {
                    WelcomeView().allowsHitTesting(false)
                }
            }
        }
    }
}

struct BrandMark: View {
    var size: CGFloat
    var tracking: CGFloat
    var body: some View {
        (Text("o") + Text("m").foregroundColor(Color.accentColor) + Text("p") + Text(".").foregroundColor(Color.accentColor))
            .font(.system(size: size, weight: .bold, design: .rounded))
            .tracking(tracking)
            .fixedSize()
    }
}

struct WelcomeView: View {
    var body: some View {
        VStack(spacing: 22) {
            BrandMark(size: 54, tracking: -1.5).padding(.leading, 4)
            Text("让思路自由展开").font(.system(size: 24, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.65)
            Text("选择一个项目，继续你的探索。").font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.horizontal, 20).frame(maxWidth: 420).padding(.top, 90).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}


/// Lives above the composer but observes only the draft, so keystrokes do not
/// invalidate the transcript or either sidebar.
struct CommandSuggestionsOverlay: View {
    @ObservedObject var model: AppModel
    @ObservedObject var composer: ComposerModel
    let anchor: CGRect
    let choose: (JSON) -> Void
    private var suggestions: [JSON] {
        let draft = composer.draft
        guard composer.dismissedQuery != draft, draft.hasPrefix("/") else { return [] }
        return CommandCompletion.matches(draft, commands: model.commandCatalog)
    }
    var body: some View {
        if !suggestions.isEmpty {
            CommandSuggestionLayer(suggestions: suggestions, selected: $composer.commandIndex, anchor: anchor, choose: choose, dismiss: { composer.dismissedQuery = composer.draft })
        }
    }
}

struct ComposerView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var composer: ComposerModel
    @Binding var menu: ComposerMenu?
    @Environment(\.colorScheme) private var colorScheme
    private var suggestions: [JSON] {
        let draft = composer.draft
        guard composer.dismissedQuery != draft, draft.hasPrefix("/") else { return [] }
        return CommandCompletion.matches(draft, commands: model.commandCatalog)
    }
    private func complete() {
        guard !suggestions.isEmpty else { return }
        composer.draft = "/" + suggestions[min(composer.commandIndex, suggestions.count - 1)]["name"].text + " "
        composer.commandIndex = 0
    }
    private func submit() { if !suggestions.isEmpty { complete() } else { model.send() } }
    private func handleKey(_ code: UInt16) -> Bool {
        guard !suggestions.isEmpty else { return false }
        switch code {
        case 48: complete()
        case 125: composer.commandIndex = (composer.commandIndex + 1) % suggestions.count
        case 126: composer.commandIndex = (composer.commandIndex + suggestions.count - 1) % suggestions.count
        case 53: composer.dismissedQuery = composer.draft
        default: return false
        }
        return true
    }
    var body: some View {
        VStack(spacing: 10) {
            if let dialog = model.dialog {
                DialogView(dialog: dialog, onResponse: model.respond).id(dialog.id)
            }
            if !model.queued.isEmpty {
                HStack { Image(systemName: "text.line.first.and.arrowtriangle.forward"); Text("等待跟进：" + model.queued.joined(separator: " · ")).lineLimit(2); Spacer() }
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            VStack(spacing: 0) {
                if !model.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.attachments) { attachment in
                                HStack(spacing: 6) {
                                    Image(systemName: attachment.image == nil ? "doc" : "photo")
                                    Text(attachment.url.lastPathComponent).lineLimit(1)
                                    Button { model.attachments.removeAll { $0.id == attachment.id } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                                }.font(.system(size: 10)).padding(7).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }.padding(.horizontal, 13).padding(.top, 12)
                }
                ComposerEditor(text: $composer.draft, enabled: model.isConnected && !model.formPending && model.dialog == nil, placeholder: model.formPending || model.dialog != nil ? "Omp 正在等待你的回答…" : model.isBusy ? "添加跟进指令…" : "描述你的想法，或输入 / 使用 Omp 命令", onSend: submit, onKey: handleKey)
                    .frame(height: 54).padding(.horizontal, 6).padding(.top, 9)
                HStack(spacing: 8) {
                    Button(action: model.chooseAttachments) {
                        Image(systemName: "plus").font(.system(size: 16, weight: .medium)).frame(width: 26, height: 26).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(.secondary).help("添加文件或图片").disabled(!model.isConnected)
                    Button { menu = .permission } label: {
                        Label(permissionTitle, systemImage: "checkmark.shield").font(.system(size: 11)).lineLimit(1)
                            .foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }.buttonStyle(.plain).disabled(!model.isConnected).accessibilityIdentifier("composer.permissions")
                        .background(GeometryReader { proxy in Color.clear.preference(key: ComposerAnchorsKey.self, value: [.permission: proxy.frame(in: .global)]) })
                    Spacer(minLength: 8)
                    ModelOptionsButton(model: model) { menu = .model }.frame(maxWidth: 300).frame(height: 26)
                        .background(GeometryReader { proxy in Color.clear.preference(key: ComposerAnchorsKey.self, value: [.model: proxy.frame(in: .global)]) })
                    if model.isBusy {
                        Button(action: model.stopGeneration) {
                            Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 30, height: 30).background(Circle().fill(Color.primary.opacity(0.07)))
                        }.buttonStyle(.plain).help("停止 ⌘.").keyboardShortcut(".", modifiers: .command)
                    }
                    Button {
                        if model.isConnected { submit() } else { Task { await model.connect() } }
                    } label: {
                        Image(systemName: model.isConnected ? "arrow.up" : "arrow.clockwise").font(.system(size: 13, weight: .bold))
                            .foregroundStyle(canSend ? Color.white : Color.secondary.opacity(0.55))
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(canSend ? Color.accentColor : Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .help(model.isConnected ? (model.isBusy ? "发送跟进消息" : "发送消息") : "重新连接")
                    .disabled(model.isConnected ? !canSend : model.isConnecting)
                }.frame(height: 30).padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 10)
            }
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(composerSurface)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.06), radius: 16, y: 5)
            )
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(composerBorder, lineWidth: 0.8).allowsHitTesting(false))
            .background(GeometryReader { proxy in Color.clear.preference(key: ComposerInputAnchorKey.self, value: proxy.frame(in: .global)) })
            Group {
                if footerStatus.isEmpty { Color.clear }
                else { Text(footerStatus).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).textSelection(.enabled).frame(maxWidth: .infinity) }
            }.frame(height: 14)
        }
        .frame(maxWidth: model.preferences.limitReaderWidth ? model.preferences.readerWidth : .infinity).padding(.horizontal, max(8, model.preferences.readerPadding)).padding(.top, 8).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .onChange(of: composer.draft) { _, _ in
            if composer.commandIndex != 0 { composer.commandIndex = 0 }
        }
    }
    private var composerSurface: Color { colorScheme == .dark ? Color(red: 44 / 255, green: 44 / 255, blue: 46 / 255) : Color(white: 0.972) }
    private var composerBorder: Color { colorScheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.075) }
    private var footerStatus: String {
        var parts = model.extensionStatuses.keys.sorted().compactMap { model.extensionStatuses[$0] }
        parts += model.extensionWidgets.keys.sorted().flatMap { model.extensionWidgets[$0] ?? [] }
        return parts.joined(separator: " · ")
    }
    private var canSend: Bool {
        model.isConnected && !model.isConnecting && !model.isTransitioning && !model.formPending && model.dialog == nil
            && (!composer.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.attachments.isEmpty)
    }
    private var permissionTitle: String { model.approvalMode.isEmpty ? (approvalModes.first { $0.0 == model.configuredApprovalMode }?.1).map { $0 + " · Omp" } ?? "沿用 Omp" : approvalModes.first { $0.0 == model.approvalMode }?.1 ?? "沿用 Omp" }
}

struct ComposerEditor: NSViewRepresentable {
    @Binding var text: String
    var enabled: Bool
    var placeholder: String = ""
    var onSend: () -> Void
    var onKey: (UInt16) -> Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = true; scroll.focusRingType = .none
        let view = InputTextView(); view.setAccessibilityIdentifier("composer.editor"); view.isRichText = false; view.drawsBackground = false
        view.font = .systemFont(ofSize: 14.5); view.textColor = .textColor; view.insertionPointColor = .textColor
        view.focusRingType = .none
        view.textContainerInset = NSSize(width: 6, height: 5)
        view.isVerticallyResizable = true; view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]; view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        view.delegate = context.coordinator; view.onSend = onSend; view.onKey = onKey
        scroll.documentView = view; return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? InputTextView else { return }
        if !view.hasMarkedText(), view.string != text { view.string = text; view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0)) }
        if view.placeholder != placeholder { view.placeholder = placeholder }
        if view.isEditable != enabled { view.isEditable = enabled }
        view.onSend = onSend; view.onKey = onKey
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor
        init(_ parent: ComposerEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) { if let view = notification.object as? NSTextView { parent.text = view.string } }
    }
}

final class InputTextView: NSTextView {
    var placeholder = "" { didSet { needsDisplay = true } }
    var showsPlaceholder: Bool { string.isEmpty && !hasMarkedText() }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder else { return }
        let inset = textContainerInset
        let rect = NSRect(x: inset.width + (textContainer?.lineFragmentPadding ?? 5), y: inset.height, width: max(0, bounds.width - inset.width * 2 - 10), height: bounds.height - inset.height)
        (placeholder as NSString).draw(in: rect, withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.secondaryLabelColor])
    }
    override func didChangeText() { super.didChangeText(); needsDisplay = true }
    var onSend: (() -> Void)?
    var onKey: ((UInt16) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, onKey?(event.keyCode) == true { return }
        if [36, 76].contains(event.keyCode), !event.modifierFlags.contains(.shift), !event.modifierFlags.contains(.option), !hasMarkedText() {
            onSend?(); return
        }
        super.keyDown(with: event)
    }
}

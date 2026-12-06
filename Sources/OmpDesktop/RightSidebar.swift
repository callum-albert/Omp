import SwiftUI

/// One right sidebar: a Chromium page like the transcript. This view only
/// keeps the native state (project, tab, BTW stream, fullscreen) in sync.
struct RightSidebar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var btw: BtwStore
    @ObservedObject var aside: AsideController
    let pane: Int

    private var tab: String { pane == 1 ? model.inspectorTab : model.secondInspectorTab }
    private var isVisible: Bool { pane == 1 ? model.showingInspector : model.showingInspector && model.secondInspector }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 32)
            titleBar
            AsideWebView(controller: aside)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                syncAll()
                if tab == "btw", isVisible { Task { await model.loadBtw() } }
            }
            .onChange(of: model.project) { _, _ in
                aside.setProject(model.project)
                aside.refreshDetails(force: true)
            }
            .onChange(of: model.sessionID) { _, _ in
                syncBtw()
                aside.refreshDetails(force: true)
                if tab == "btw", isVisible { Task { await model.loadBtw() } }
            }
            .onChange(of: model.inspectorTab) { _, value in
                guard pane == 1 else { return }
                aside.setTab(value)
                if value == "btw", isVisible { Task { await model.loadBtw() } }
            }
            .onChange(of: model.secondInspectorTab) { _, value in
                guard pane == 2 else { return }
                aside.setTab(value)
                if value == "btw", isVisible { Task { await model.loadBtw() } }
            }
            .onChange(of: model.fullscreenInspector) { _, value in
                aside.setFullscreen(value == pane)
            }
            .onChange(of: model.showingInspector) { _, showing in
                if showing {
                    syncAll()
                    if tab == "btw", isVisible { Task { await model.loadBtw() } }
                }
            }
            .onChange(of: model.secondInspector) { _, open in
                guard pane == 2 else { return }
                if open { syncAll() }
            }
            .onChange(of: model.isConnected) { _, connected in
                aside.setConnection(connected: connected, model: model.modelName)
                if connected, tab == "btw", isVisible { Task { await model.loadBtw() } }
            }
            .onChange(of: model.modelName) { _, _ in
                aside.setConnection(connected: model.isConnected, model: model.modelName)
                syncBtw()
            }
            .onChange(of: model.isBusy) { _, busy in
                guard !busy else { return }
                aside.filesMayHaveChanged()
                aside.refreshDetails(force: true)
            }
            .onChange(of: model.todos) { _, _ in aside.refreshDetails() }
            .onChange(of: model.subagents) { _, _ in aside.refreshDetails() }
            .onChange(of: model.contextPercent) { _, _ in aside.refreshDetails() }
            .onChange(of: btw.messages) { _, _ in syncBtw() }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 4) {
            tabButton("开始", systemImage: "safari", value: "start")
            tabButton("文件", systemImage: "folder", value: "files")
            tabButton("顺便问", systemImage: "bubble.left", value: "btw")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .ompContentBackground))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }
    }

    private func tabButton(_ title: String, systemImage: String, value: String) -> some View {
        Button {
            if pane == 1 { model.inspectorTab = value } else { model.secondInspectorTab = value }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 13))
                Text(title).font(.system(size: 11))
            }
            .foregroundStyle(tab == value ? Color.primary : Color.secondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(tab == value ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(tab == value ? .isSelected : [])
        .accessibilityIdentifier("inspector.\(pane).tab.\(value)")
    }

    private func syncAll() {
        aside.setProject(model.project)
        aside.setTab(tab)
        aside.setConnection(connected: model.isConnected, model: model.modelName)
        aside.refreshDetails(force: true)
        aside.setFullscreen(model.fullscreenInspector == pane)
        syncBtw()
    }

    private func syncBtw() {
        aside.showBtw(btw.messages, model: model.modelName)
    }
}

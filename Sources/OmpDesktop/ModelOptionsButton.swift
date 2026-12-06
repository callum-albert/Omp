import SwiftUI
import OmpCore

struct ModelOptionsButton: View {
    @ObservedObject var model: AppModel
    var action: () -> Void
    private var title: String {
        if model.isConnecting { return "正在连接 Omp…" }
        return model.modelName + (model.thinking == "off" ? "" : "  " + model.thinking)
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 330)
        .contentShape(Rectangle())
        .help("模型与推理等级")
        .accessibilityIdentifier("composer.model-picker")
    }
}

struct ModelOptionsPanel: View {
    @ObservedObject var model: AppModel
    var dismiss: () -> Void
    @ViewState private var pane = "root"
    @ViewState private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if pane == "root" {
                row("模型", value: model.modelProvider.isEmpty ? model.modelName : "\(model.modelName) · \(model.modelProvider)") { pane = "model" }.disabled(!model.isConnected)
                row("推理等级", value: model.thinking) { pane = "thinking" }.disabled(!model.isConnected)
                Divider().padding(.horizontal, 10).padding(.vertical, 1)
                HStack(spacing: 6) {
                    Text("启用智能体团队协作")
                    Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(.tertiary)
                        .help("允许 Omp 在同一任务中自动并行启动子智能体（Omp 设置 task.autoParallel）。")
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(get: { model.autoParallel != "off" }, set: { enabled in Task { await model.setAgentTeam(enabled) } }))
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                        .disabled(!model.isConnected || model.teamSaving)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 10).padding(.vertical, 8)
                if !model.isConnected {
                    HStack {
                        Text(model.isConnecting ? "正在连接 Omp…" : "尚未连接 Omp").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("重新连接") { Task { await model.connect(); await model.loadModels() } }.disabled(model.isConnecting)
                    }
                } else if !model.canChangeSession {
                    Text("当前任务结束后可更改设置。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Button { pane = "root" } label: { Label(pane == "model" ? "选择模型" : "推理等级", systemImage: "chevron.left") }.buttonStyle(.plain).font(.headline)
                if pane == "model" {
                    TextField("搜索模型或服务商", text: $query).textFieldStyle(.roundedBorder)
                    let filtered = model.availableModels.filter {
                        query.isEmpty || ($0["name"].text + " " + $0["id"].text + " " + $0["provider"].text).localizedCaseInsensitiveContains(query)
                    }
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(filtered.enumerated()), id: \.offset) { _, item in
                                Button { Task { await model.selectModel(item); pane = "root"; dismiss() } } label: {
                                    HStack { VStack(alignment: .leading, spacing: 4) { Text(item["name"].string ?? item["id"].text).lineLimit(2); Text(item["provider"].text).font(.caption).foregroundStyle(.secondary) }; Spacer(); if model.modelID == item["id"].text && model.modelProvider == item["provider"].text { Image(systemName: "checkmark") } }.padding(9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(!model.canChangeSession)
                            }
                            if model.availableModels.isEmpty { Text(model.isConnected ? "正在读取模型…" : "连接 Omp 后可选择模型。").font(.caption).foregroundStyle(.secondary).padding() }
                        }
                    }.frame(height: 260)
                } else {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(model.thinkingLevels, id: \.self) { level in
                                Button { model.setThinking(level); pane = "root"; dismiss() } label: {
                                    HStack { Text(level); Spacer(); if level == model.thinking { Image(systemName: "checkmark") } }.padding(9).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(!model.canChangeSession)
                            }
                            if model.thinkingLevels.isEmpty { Text("Omp 尚未返回可用的推理等级。").font(.caption).foregroundStyle(.secondary).padding() }
                        }
                    }.frame(height: 240)
                }
            }
        }
        .padding(10)
        .frame(width: 320, height: pane == "root" ? nil : pane == "model" ? 360 : 300, alignment: .topLeading)
        .task(id: model.isConnected) {
            guard model.isConnected else { return }
            let stale = Date().timeIntervalSince(model.modelsLoadedAt ?? .distantPast) > 300
            if model.availableModels.isEmpty || stale { await model.loadModels() }
        }
    }
    private func row(_ title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { HStack(spacing: 10) { Text(title).foregroundStyle(.primary); Spacer(); Text(value).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }.font(.system(size: 13)).padding(.horizontal, 10).padding(.vertical, 9).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}



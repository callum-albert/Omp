import AppKit
import SwiftUI
import OmpCore

struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var updater = AppUpdater.shared
    @ViewState private var values: DesktopPreferences
    @ViewState private var tab = "appearance"
    init(model: AppModel) { self.model = model; _values = ViewState(initialValue: model.preferences) }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("设置").font(.title2.bold()).padding(.top, 46).padding(.bottom, 18)
                category("外观与阅读", icon: "textformat.size", id: "appearance")
                category("本机 Omp", icon: "terminal", id: "connection")
                category("Omp 配置", icon: "gearshape.2", id: "configuration")
                category("Omp 边界", icon: "shield.lefthalf.filled", id: "boundary")
                category("归档与隐藏", icon: "archivebox", id: "archive")
                category("扩展和技能", icon: "puzzlepiece.extension", id: "inventory")
                Spacer()
                Text("Omp Desktop").font(.caption).foregroundStyle(.tertiary)
            }.padding(.horizontal, 20).padding(.bottom, 20).frame(width: 190).frame(maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 0.5) }
            VStack(alignment: .leading, spacing: 0) {
                Text(["appearance": "外观与阅读", "connection": "本机 Omp", "archive": "归档与隐藏", "inventory": "扩展和技能", "configuration": "Omp 配置", "boundary": "Omp 边界"][tab] ?? "设置").font(.title2.weight(.semibold)).padding(.horizontal, 28).padding(.top, 46)
                if tab == "configuration" { ConfigurationView(model: model) }
                else {
                Form {
                    if tab == "boundary" { BoundaryView() }
                    else if tab == "appearance" {
                        Section("外观") {
                            Picker("配色", selection: appearanceBinding) { Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark") }.pickerStyle(.segmented)
                        }
                        Section("会话阅读区") {
                            metric("正文字号", key: \.fontSize, range: 12...24, step: 1, defaultValue: 16)
                            Toggle("限制阅读宽度", isOn: Binding(get: { values.limitReaderWidth }, set: { values.limitReaderWidth = $0; saveAppearance() }))
                            if values.limitReaderWidth { metric("阅读宽度", key: \.readerWidth, range: 600...3200, step: 20, defaultValue: 2400) }
                            metric("左右留白", key: \.readerPadding, range: 0...120, step: 4, defaultValue: 8)
                            Text("即时生效。以上均为桌面端偏好，不写入 Omp 配置。默认：跟随系统、字号 16、不限宽、留白 8。").font(.caption).foregroundStyle(.secondary)
                        }
                        Section("Omp 显示设置（与 CLI 共用）") {
                            Toggle("显示思考过程", isOn: Binding(get: { !model.hideThinking }, set: { value in Task { await model.setDisplaySetting("hideThinkingBlock", value: value ? "false" : "true") } }))
                            Picker("工具调用", selection: Binding(get: { model.toolActivity }, set: { value in Task { await model.setDisplaySetting("display.toolActivity", value: value) } })) {
                                Text("隐藏").tag("hidden"); Text("简洁").tag("concise"); Text("详细").tag("detailed")
                            }
                            Button("恢复 Omp 显示默认值") { Task { await model.resetDisplaySettings() } }
                            Text("默认：显示思考（hideThinkingBlock=false）、工具调用详细（display.toolActivity=detailed）。这两项会通过官方 `omp config set` 写入 Omp 全局配置，与 CLI 共用；omitThinking 仍由 Omp 管理。").font(.caption).foregroundStyle(.secondary)
                        }.disabled(!model.displaySettingsLoaded || model.displaySettingsSaving)
                        Section("执行进度（仅此应用）") {
                            Toggle("自动折叠执行进度", isOn: Binding(get: { values.hideProgressMessages }, set: { values.hideProgressMessages = $0; saveAppearance() }))
                            Text("默认：开。模型在一轮中输出的步骤说明会即时显示；结束后自动折叠成可展开的“执行进度”，最终回复保持展开。只有标点的过渡消息始终不显示。此项仅影响桌面端，不写 Omp 配置。").font(.caption).foregroundStyle(.secondary)
                        }
                        Section {
                            Button("恢复外观与阅读默认值") { values.appearance = "system"; values.fontSize = 16; values.limitReaderWidth = false; values.readerWidth = 2400; values.readerPadding = 8; values.hideProgressMessages = true; saveAppearance() }
                        }
                    } else if tab == "archive" {
                        Section("已归档工作目录") {
                            Text("归档目录会同时隐藏其下所有会话，取消归档后恢复显示。").font(.caption).foregroundStyle(.secondary)
                            ForEach(model.archivedProjects.sorted(), id: \.self) { path in
                                HStack { Text(path).font(.caption).textSelection(.enabled); Spacer(); Button("取消归档") { model.unarchiveWorkspace(path) } }
                            }
                        }
                        Section("空会话") {
                            HStack {
                                Text("没有消息的会话文件，Omp 的恢复列表不会显示它们。")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Text("\(model.emptySessions.count) 个").font(.caption).foregroundStyle(.secondary)
                                Button("刷新") { Task { await model.loadEmptySessions() } }.buttonStyle(.link).font(.caption)
                            }
                            if model.emptySessions.isEmpty {
                                Text("没有空会话").foregroundStyle(.secondary)
                            } else {
                                ForEach(model.emptySessions.prefix(8)) { session in
                                    HStack(spacing: 8) {
                                        Text(session.title).lineLimit(1)
                                        Spacer()
                                        Text(URL(fileURLWithPath: session.cwd).lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                if model.emptySessions.count > 8 {
                                    Text("另有 \(model.emptySessions.count - 8) 个").font(.caption).foregroundStyle(.secondary)
                                }
                                Button(role: .destructive) {
                                    Task { await model.trashEmptySessions() }
                                } label: {
                                    HStack(spacing: 6) {
                                        if model.cleaningEmptySessions { ProgressView().controlSize(.small) }
                                        Text(model.cleaningEmptySessions ? "正在清理…" : "一键移到废纸篓")
                                    }
                                }.disabled(model.cleaningEmptySessions)
                            }
                            Text("删除会移到废纸篓，可随时恢复；正在被 Omp 占用的会话会跳过。").font(.caption).foregroundStyle(.secondary)
                        }
                        Section("已归档会话") {
                            Text("归档只隐藏桌面列表，原始会话仍由 Omp 保存。").font(.caption).foregroundStyle(.secondary)
                            let sessions = model.sessions.filter { model.archived.contains($0.id) }
                            if sessions.isEmpty { Text("没有已归档的会话").foregroundStyle(.secondary) }
                            ForEach(sessions) { session in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) { Text(session.title).lineLimit(1); Text(session.cwd).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                    Spacer()
                                    Button("取消归档") { model.toggleArchive(session.id) }
                                }
                            }
                        }
                        Section("已隐藏的工作目录") {
                            if model.hiddenProjects.isEmpty { Text("没有隐藏的目录").foregroundStyle(.secondary) }
                            ForEach(model.hiddenProjects.sorted(), id: \.self) { path in
                                HStack { Text(path).font(.caption).lineLimit(2); Spacer(); Button("重新显示") { model.hiddenProjects.remove(path); UserDefaults.standard.set(Array(model.hiddenProjects), forKey: "desktop.hiddenProjects") } }
                            }
                        }
                    } else if tab == "inventory" {
                        Section {
                            Text("只读展示。安装、更新、禁用和移除均由 Omp 管理。技能清单来自 omp skill list，插件来自 omp plugin list，并列出本地扩展目录。").font(.caption).foregroundStyle(.secondary)
                            Button("刷新清单") { Task { await model.loadInventory() } }.disabled(model.environment == nil)
                            if let error = model.inventoryError { Text(error).font(.caption).foregroundStyle(.orange) }
                        }
                        Section("扩展与插件 · \(model.installedExtensions.count)") {
                            if model.installedExtensions.isEmpty { Text("没有发现已安装扩展").foregroundStyle(.secondary) }
                            ForEach(model.installedExtensions, id: \.pretty) { item in inventoryRow(item) }
                        }
                        Section("技能 · \(model.installedSkills.count)") {
                            if model.installedSkills.isEmpty { Text("没有发现技能").foregroundStyle(.secondary) }
                            ForEach(model.installedSkills, id: \.pretty) { item in inventoryRow(item) }
                        }
                    } else {
                        Section("连接") {
                            HStack {
                                TextField("可执行文件", text: $values.executable, prompt: Text("自动查找 omp"))
                                Button("选择…") { pick(directory: false) { values.executable = $0 } }
                            }
                            TextField("Profile", text: $values.profile, prompt: Text("沿用 Shell 环境"))
                            Toggle("继承登录 Shell 环境", isOn: $values.inheritShell)
                            Button("恢复连接默认值") { values.executable = ""; values.profile = ""; values.inheritShell = true; values.historyRoot = "" }
                            Text("默认自动查找 Omp、沿用 Shell Profile 并继承登录环境。保存连接后生效。").font(.caption).foregroundStyle(.secondary)
                        }
                        Section("会话发现") {
                            HStack {
                                TextField("补充历史目录", text: $values.historyRoot, prompt: Text("可选"))
                                Button("选择…") { pick(directory: true) { values.historyRoot = $0 } }
                            }
                            Text("复用原版 Omp 的配置、扩展和会话。模型与凭据由 Omp 管理。") .font(.caption).foregroundStyle(.secondary)
                        }
                        if let env = model.environment {
                            Section("当前连接") {
                                LabeledContent("版本", value: env.version)
                                LabeledContent("会话目录") { Text(env.sessionRoots.map(\.path).joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled) }
                                LabeledContent("配置目录") { Text(env.agentDirectory).font(.caption.monospaced()).textSelection(.enabled) }
                            }
                        }
                        Section("软件更新") {
                            LabeledContent("当前版本", value: updater.currentVersion)
                            updateStatus
                            Text("通过 GitHub Releases 检查并安装新版本。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.formStyle(.grouped).scrollContentBackground(.hidden).background(Color(nsColor: .textBackgroundColor))
                }
                if tab == "connection" {
                    HStack {
                        Text(model.canChangeSession ? "保存后重新连接 Omp。" : "任务结束后可更改连接。") .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("保存连接") {
                            var prefs = model.preferences
                            prefs.executable = values.executable; prefs.profile = values.profile; prefs.inheritShell = values.inheritShell; prefs.historyRoot = values.historyRoot
                            model.savePreferences(prefs)
                            Task { if !model.project.isEmpty { await model.connect() }; await model.refreshSessions() }
                        }.buttonStyle(.borderedProminent).disabled(!model.canChangeSession)
                    }.padding(24)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(Color(nsColor: .textBackgroundColor)).frame(minWidth: 820, minHeight: 580)
        .task { await model.refreshDisplaySettings() }
        .task(id: tab) { if tab == "inventory" { await model.loadInventory() }; if tab == "archive" { await model.refreshSessions(); await model.loadEmptySessions() } }
    }
    @ViewBuilder private var updateStatus: some View {
        switch updater.state {
        case .idle:
            HStack {
                Text("尚未检查更新。").foregroundStyle(.secondary)
                Spacer()
                Button("检查更新") { updater.checkForUpdates(userInitiated: true) }
            }
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检查更新…").foregroundStyle(.secondary)
            }
        case .upToDate(let version):
            HStack {
                Text("Omp \(version) 已是最新版本。").foregroundStyle(.secondary)
                Spacer()
                Button("再次检查") { updater.checkForUpdates(userInitiated: true) }
            }
        case .available(let release):
            VStack(alignment: .leading, spacing: 8) {
                Text("发现新版本 \(release.tagName)")
                HStack {
                    Button("立即更新到 \(release.tagName)") { updater.installUpdate(release) }
                    Button("在 GitHub 查看") { NSWorkspace.shared.open(release.htmlURL) }
                }
            }
        case .downloading(let release, let progress):
            VStack(alignment: .leading, spacing: 8) {
                if let progress = progress { ProgressView(value: progress, total: 1) } else { ProgressView() }
                Text("正在下载 \(release.tagName)…").foregroundStyle(.secondary)
            }
        case .installing(let release):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在安装 \(release.tagName)…").foregroundStyle(.secondary)
            }
        case .readyToRestart(let release):
            VStack(alignment: .leading, spacing: 8) {
                Text("\(release.tagName) 已安装，重启后生效。")
                Button("立即重启") { updater.restartToApplyUpdate() }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).foregroundStyle(.orange)
                Button("重试") { updater.checkForUpdates(userInitiated: true) }
            }
        }
    }

    private func inventoryRow(_ item: JSON) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item["name"].string ?? item["package"].string ?? item.string ?? "扩展").font(.system(size: 13, weight: .medium))
            if let description = item["description"].string { Text(description).font(.caption).foregroundStyle(.secondary) }
            let path = item["filePath"].string ?? item["path"].string
            if let path { Text(path).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary).textSelection(.enabled) }
        }.padding(.vertical, 4)
    }
    private func category(_ title: String, icon: String, id: String) -> some View {
        Button { tab = id } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(tab == id ? Color.primary.opacity(0.065) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
    }
    private var appearanceBinding: Binding<String> { Binding(get: { values.appearance }, set: { values.appearance = $0; saveAppearance() }) }
    private func metric(_ title: String, key: WritableKeyPath<DesktopPreferences, Double>, range: ClosedRange<Double>, step: Double, defaultValue: Double) -> some View {
        HStack {
            Text(title).frame(width: 70, alignment: .leading)
            Slider(value: Binding(get: { values[keyPath: key] }, set: { values[keyPath: key] = $0; saveAppearance() }), in: range, step: step)
            Text("\(Int(values[keyPath: key]))").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            Button { values[keyPath: key] = defaultValue; saveAppearance() } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(.plain).help("恢复默认：\(Int(defaultValue))")
        }
    }
    private func saveAppearance() {
        var prefs = model.preferences
        prefs.appearance = values.appearance; prefs.fontSize = values.fontSize; prefs.limitReaderWidth = values.limitReaderWidth; prefs.readerWidth = values.readerWidth; prefs.readerPadding = values.readerPadding; prefs.hideProgressMessages = values.hideProgressMessages
        model.savePreferences(prefs)
    }
    private func pick(directory: Bool, receive: (String) -> Void) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = directory; panel.canChooseFiles = !directory; panel.showsHiddenFiles = !directory
        if panel.runModal() == .OK, let url = panel.url { receive(url.path) }
    }
}

struct ModelPickerView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var search = ""
    @ViewState private var loading = true
    private var filtered: [JSON] {
        model.availableModels.filter { search.isEmpty || ($0["provider"].text + " " + $0["id"].text + " " + $0["name"].text).localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack { Text("模型与推理").font(.headline); Spacer(); if loading { ProgressView().controlSize(.small) } }
            if !model.thinkingLevels.isEmpty {
                Text("推理等级").font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(model.thinkingLevels, id: \.self) { level in
                        Button(level) { model.setThinking(level) }.buttonStyle(.bordered).tint(level == model.thinking ? .accentColor : .secondary)
                    }
                }.disabled(!model.canChangeSession)
            }
            TextField("搜索模型或服务商", text: $search).textFieldStyle(.roundedBorder)
            List(filtered, id: \.pretty) { item in
                Button { Task { await model.selectModel(item); if model.modelID == item["id"].text { dismiss() } } } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item["name"].string ?? item["id"].text).font(.system(size: 13, weight: .medium))
                            Text(item["provider"].text + " / " + item["id"].text).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item["id"].text == model.modelID && item["provider"].text == model.modelProvider { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }.padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.listStyle(.inset)
            if !loading && filtered.isEmpty { Text("没有匹配的模型。可先在终端运行 omp setup 或 omp login。") .font(.caption).foregroundStyle(.secondary) }
            HStack { Spacer(); Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(18).frame(width: 430, height: 460)
        .task { await model.loadModels(); loading = false }
    }
}

struct DialogView: View {
    let dialog: UserDialog
    let onResponse: (JSON) -> Void
    @ViewState private var text = ""
    @ViewState private var selections: [String: Set<String>] = [:]
    @ViewState private var freeText: [String: String] = [:]
    private var request: JSON { dialog.request }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Omp 需要你的回应", systemImage: "hand.raised").font(.system(size: 11)).foregroundStyle(.secondary)
            if request["title"].text.count > 100 || request["title"].text.contains("\n") {
                ScrollView { Text(request["title"].text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 120)
            } else {
                Text(request["title"].string ?? "请确认").font(.system(size: 15, weight: .semibold)).textSelection(.enabled)
            }
            if let message = request["message"].string { ScrollView { Text(message).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180) }
            switch request["method"].text {
            case "confirm": EmptyView()
            case "select":
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(request["options"].array.enumerated()), id: \.offset) { index, option in
                            Button { send(["value": option]) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(option.text).font(.system(size: 13, weight: .medium))
                                    if request["optionDetails"].array.indices.contains(index), let detail = request["optionDetails"].array[index]["description"].string {
                                        Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                                    }
                                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)

                        }
                    }
                }.frame(maxHeight: 190)
            case "editor": TextEditor(text: $text).font(.system(size: 13, design: .monospaced)).frame(height: 210).border(.quaternary)
            case "ask":
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(request["questions"].array, id: \.pretty) { question in
                            let id = question["id"].text
                            VStack(alignment: .leading, spacing: 9) {
                                Text(question["question"].text).font(.system(size: 13, weight: .medium)).textSelection(.enabled)
                                ForEach(question["options"].array, id: \.pretty) { option in
                                    let label = option["label"].text
                                    Toggle(isOn: Binding(get: { selections[id, default: []].contains(label) }, set: { value in
                                        if question["multi"].bool { if value { selections[id, default: []].insert(label) } else { selections[id, default: []].remove(label) } }
                                        else { selections[id] = value ? [label] : [] }
                                    })) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(label)
                                            if let description = option["description"].string { Text(description).font(.caption).foregroundStyle(.secondary) }
                                        }
                                    }.toggleStyle(.checkbox)
                                }
                                TextField("或输入自己的答案", text: Binding(get: { freeText[id] ?? "" }, set: { freeText[id] = $0 })).textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }.frame(maxHeight: 390)
            default:
                if request["secret"].bool { SecureField(request["placeholder"].string ?? "输入", text: $text).textFieldStyle(.roundedBorder) }
                else { TextField(request["placeholder"].string ?? "输入", text: $text).textFieldStyle(.roundedBorder) }
            }
            HStack {
                Button("取消") { send(["cancelled": .bool(true)]) }.keyboardShortcut(.cancelAction)
                Spacer()
                if request["method"].text == "confirm" {
                    Button("拒绝") { send(["confirmed": .bool(false)]) }
                    Button("允许 · ↵") { send(["confirmed": .bool(true)]) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else if request["method"].text == "select", !request["options"].array.isEmpty {
                    Button(request["options"].array[selectedIndex].text + " · ↵") { send(["value": request["options"].array[selectedIndex]]) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    Button("提交") {
                        if request["method"].text == "ask" {
                            let answers = request["questions"].array.map { question -> JSON in
                                let id = question["id"].text
                                return .object(["id": .string(id), "selectedOptions": .array((selections[id] ?? []).sorted().map(JSON.string)), "customInput": .string(freeText[id] ?? "")])
                            }
                            send(["answers": .array(answers)])
                        } else { send(["value": .string(text)]) }
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(18).frame(maxWidth: .infinity).floatingSurface()
        .background {
            if request["method"].text == "confirm" {
                ApprovalReturnKey { send(["confirmed": .bool(true)]) }.frame(width: 0, height: 0)
            } else if request["method"].text == "select", !request["options"].array.isEmpty {
                ApprovalReturnKey { send(["value": request["options"].array[selectedIndex]]) }.frame(width: 0, height: 0)
            }
        }.onAppear { text = request["prefill"].text }
    }
    private var selectedIndex: Int { DialogChoice.defaultIndex(request) }
    private func send(_ fields: [String: JSON]) { var value = fields; value["id"] = .string(dialog.id); onResponse(.object(value)) }
}

struct BoundaryView: View {
    var body: some View {
        Group {
            Section("一句话结论") {
                Text("这是本机 Omp 的桌面界面，不是第二个 Omp。会话、模型、凭据、扩展和 agent 循环都由本机 Omp 执行；桌面端不包含、不 fork、不修改 Omp 源码或二进制。")
                    .boundaryText()
                Text("桌面端只通过公开的 `omp` CLI / RPC 使用 Omp。遇到 RPC 没有的能力时记录为兼容缺口，不在桌面端重建。")
                    .boundaryText()
            }
            Section("会直接写入 Omp 配置（与 CLI 共用）") {
                boundaryLine("显示思考过程", defaultText: "默认：显示", detail: "写 Omp 键 hideThinkingBlock；影响 CLI 和所有 Omp 会话，修改前请知悉。")
                boundaryLine("工具调用显示", defaultText: "默认：详细", detail: "写 Omp 键 display.toolActivity；与 CLI 共用。")
                boundaryLine("智能体团队协作", defaultText: "默认：关闭", detail: "写 Omp 键 task.autoParallel；该能力及语义由 Omp 管理。")
                boundaryLine("Omp 配置页", defaultText: "默认值由 Omp 提供", detail: "该页每个键都通过官方 `omp config get/set/reset` 读写，与 CLI 共用；恢复默认会移除全局覆盖。")
                boundaryLine("输入框里的工具权限", defaultText: "默认：沿用 Omp", detail: "仅通过本次启动参数 --approval-mode 生效，不写 Omp 配置文件；多会话时每个 Omp 进程保持自己的启动模式，切换会话会显示该进程的实际权限。修改会重启当前会话的 Omp 进程，后台会话保持原模式。Omp 配置页里的 tools.approvalMode 才是 Omp 全局默认。")
            }
            Section("多会话并行") {
                Text("每个会话使用一个独立的 omp --mode rpc-ui 进程，均通过公开 RPC/CLI 使用 Omp。切换只切换当前 active 会话，后台会话任务继续运行；跨目录直接使用目标会话进程的 cwd，不再通过 switch_session 重启当前进程。")
                    .boundaryText()
                Text("后台运行时会保留忙状态、待确认的批准/选择/表单、通知和错误；侧栏显示转圈、待确认计数和异常标记。空闲且无待处理内容的运行时会回收进程，会话仍由 Omp 持久化。")
                    .boundaryText()
            }
            Section("仅桌面端，不写 Omp 配置") {
                boundaryLine("外观与阅读", defaultText: "默认：跟随系统、字号 16、不限宽、留白 8", detail: "配色、字号、阅读宽度、左右留白、自动折叠执行进度、左右侧栏宽度、窗口布局。")
                boundaryLine("本机启动偏好", defaultText: "默认：自动发现 omp、继承 shell、无额外历史目录", detail: "omp 路径、profile、是否继承登录 shell、额外历史目录。只影响本应用如何启动 Omp。")
                boundaryLine("会话列表偏好", defaultText: "默认：全部显示、按上次结束顺序稳定排列", detail: "置顶、归档、空会话筛选、会话顺序、内存中的会话快照缓存；不写入 Omp 配置，也不改写会话内容。")
                boundaryLine("顺便问侧栏", defaultText: "默认：自动跟随最新话题、自动滚动", detail: "btw 的本地显示缓存和滚动状态是桌面端行为；问答本身通过 Omp 的 btw RPC 完成。")
            }
            Section("通过 Omp 公共接口完成") {
                Text("会话恢复/切换/新建/分叉/重命名、模型与思考强度、发送/停止、btw、扩展/技能与配置查询，都调用 Omp 的 CLI 或 RPC。会话的主写入、凭据、profile 和扩展加载都由 Omp 负责。")
                    .boundaryText()
                Text("会话发现只读取有界的 JSONL 元数据用于列表；正常恢复和写入通过 Omp，不直接改写会话内容。")
                    .boundaryText()
            }
            Section("对 Omp 数据的唯一文件操作") {
                Text("删除会话 / 清理空会话：Omp RPC 没有公开删除接口。桌面端只把会话 JSONL 及其 subagent 目录移到废纸篓（可恢复），不触碰 Omp 源码、配置、凭据或扩展代码。")
                    .boundaryText()
            }
            Section("不会做 / 需要先讨论") {
                Text("不修改 Omp 源码、二进制或扩展代码；不 fork agent loop；不复制凭据；不静默自动批准、禁用扩展或覆盖模型默认值；不把桌面私有设置伪装成 Omp 设置。")
                    .boundaryText()
                Text("如果某个需求必须改 Omp 源码/二进制/扩展代码才能实现，先停下来和你讨论，不自行实现。")
                    .boundaryText()
            }
            Section("换一台电脑") {
                Text("安装兼容版本的 Omp，先在终端完成登录、模型和凭据配置；安装本应用并选择 omp 路径即可。")
                    .boundaryText()
                Text("Omp 的会话、配置、扩展由 Omp profile 携带；本应用只携带自己的桌面偏好。若使用自定义 profile 或历史目录，在「本机 Omp」里重新指定。")
                    .boundaryText()
            }
        }
    }
    private func boundaryLine(_ title: String, defaultText: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text(defaultText).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 2)
    }
}

private extension Text {
    func boundaryText() -> some View {
        self.font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

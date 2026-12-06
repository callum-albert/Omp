import SwiftUI
import OmpCore

struct ConfigurationView: View {
    @ObservedObject var model: AppModel
    @ViewState private var current: [String: JSON] = [:]
    @ViewState private var defaults: [String: JSON] = [:]
    @ViewState private var search = ""
    @ViewState private var showAll = false
    @ViewState private var category = "全部分类"
    @ViewState private var modifiedOnly = false
    @ViewState private var loading = false
    @ViewState private var savingKey: String?
    @ViewState private var error: String?
    @ViewState private var showingResetAll = false

    init(model: AppModel, initialValues: [String: JSON] = [:], initialDefaults: [String: JSON] = [:]) {
        self.model = model
        _current = ViewState(initialValue: initialValues); _defaults = ViewState(initialValue: initialDefaults)
    }
    private var keys: [String] {
        current.keys.filter { key in
            let schema = current[key]!
            guard schema.object?["value"] != nil, !schema["redacted"].bool else { return false }
            let info = ConfigurationCatalog.info(key, schema: schema)
            let matches = search.isEmpty || (key + " " + info.title + " " + info.explanation).localizedCaseInsensitiveContains(search)
            return matches && (showAll || !search.isEmpty || ConfigurationCatalog.entries[key] != nil) && (category == "全部分类" || info.group == category) && (!modifiedOnly || schema["value"] != defaults[key]?["value"])
        }.sorted()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Omp 配置").font(.title2.bold())
                Text("与本机 Omp 共用配置。每项先说明用途，再调整设置；恢复默认会移除该项的全局覆盖。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("⚠️ 此页修改的是全局配置，会影响终端中的 omp CLI 和此桌面应用。")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("一键恢复全部默认值") { showingResetAll = true }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .disabled(!model.canChangeSession || loading || savingKey != nil)
                        .confirmationDialog("恢复全部默认值", isPresented: $showingResetAll, titleVisibility: .visible) {
                            Button("恢复全部", role: .destructive) { Task { await resetAll() } }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("将移除所有全局配置覆盖，恢复到 Omp 默认值。此操作不可撤销。")
                        }
                    Text("慎用：会移除所有全局配置覆盖").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(.bottom, 6)
            HStack(spacing: 10) {
                HStack(spacing: 7) { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField("搜索功能、说明或配置键", text: $search).textFieldStyle(.plain) }.padding(9).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                Button { Task { await load(refreshDefaults: true) } } label: { Image(systemName: "arrow.clockwise") }.help("刷新配置与默认值").disabled(loading || savingKey != nil)
            }
            HStack {
                Picker("配置范围", selection: $showAll) { Text("常用设置").tag(false); Text("全部设置").tag(true) }.pickerStyle(.segmented).labelsHidden().frame(width: 190)
                Spacer(minLength: 8)
                Picker("分类", selection: $category) {
                    Text("全部分类").tag("全部分类")
                    ForEach(ConfigurationCatalog.groups, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 130)
            }
            Toggle("只看与默认值不同的设置", isOn: $modifiedOnly).font(.caption).toggleStyle(.checkbox)
            if let error { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            if loading && current.isEmpty {
                VStack { Spacer(); ProgressView("读取 Omp 配置…"); Spacer() }.frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(ConfigurationCatalog.groups, id: \.self) { group in
                            let groupKeys = keys.filter { ConfigurationCatalog.info($0, schema: current[$0]!).group == group }
                            if !groupKeys.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(group).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 2)
                                    ForEach(groupKeys, id: \.self) { key in
                                        ConfigurationRow(key: key, schema: current[key]!, builtin: defaults[key]?["value"] ?? .null, enabled: model.canChangeSession && !loading && savingKey == nil) { value, reset in
                                            try await write(key, value: value, reset: reset)
                                        }
                                    }
                                }
                            }
                        }
                        if keys.isEmpty { Text("没有匹配的设置").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30) }
                        Text("项目配置、环境变量和启动参数可能覆盖全局值；以刷新后的当前值为准。凭据不在此页展示。终端专属设置只影响 CLI。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 10)
                            .padding(.bottom, 10)
                    }.padding(.trailing, 4)
                }
            }
        }.padding(.horizontal, 26).padding(.top, 20).padding(.bottom, 20)
        .task { if current.isEmpty { await load(refreshDefaults: true) } }
    }
    private func load(refreshDefaults: Bool) async {
        guard let env = model.environment else { error = "请先连接本机 Omp。"; return }
        loading = true; error = nil; defer { loading = false }
        do {
            async let values = model.officialCLI(["config", "list"])
            if refreshDefaults || defaults.isEmpty { defaults = try await OmpCLI.defaults(executable: env.executable).object ?? [:] }
            current = try await values.object ?? [:]
        } catch { self.error = error.localizedDescription }
    }
    private func resetAll() async {
        loading = true; error = nil; defer { loading = false }
        do {
            for key in current.keys {
                _ = try await model.officialCLI(["config", "reset", key])
            }
            await load(refreshDefaults: true)
        } catch { self.error = "重置失败: \(error.localizedDescription)" }
    }
    private func write(_ key: String, value: String, reset: Bool) async throws -> (JSON, String) {
        guard savingKey == nil, model.canChangeSession else { throw OmpError("请在当前操作结束后重试。") }
        savingKey = key; defer { savingKey = nil }
        let result = try await model.officialCLI(reset ? ["config", "reset", key] : ["config", "set", key, value])
        await load(refreshDefaults: false); await model.refreshDisplaySettings()
        guard self.error == nil, let actual = current[key]?["value"] else { throw OmpError(self.error ?? "配置已写入，但刷新失败，请重新读取。") }
        let message = result["overriddenBy"] == .null ? (reset ? "已恢复默认（移除全局覆盖）。" : "已保存。部分设置在下次任务或重连后生效。") : "全局值已更新；项目或环境仍在覆盖此设置。"
        return (actual, message)
    }
}

struct ConfigurationRow: View {
    let key: String
    let schema: JSON
    let builtin: JSON
    let enabled: Bool
    let save: (String, Bool) async throws -> (JSON, String)
    @ViewState private var edit: String
    @ViewState private var saving = false
    @ViewState private var message: String?
    @ViewState private var failed = false
    private var info: ConfigurationInfo { ConfigurationCatalog.info(key, schema: schema) }
    private var changed: Bool { edit != Self.input(schema["value"]) }
    init(key: String, schema: JSON, builtin: JSON, enabled: Bool, save: @escaping (String, Bool) async throws -> (JSON, String)) {
        self.key = key; self.schema = schema; self.builtin = builtin; self.enabled = enabled; self.save = save
        _edit = ViewState(initialValue: Self.input(schema["value"]))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text(info.title).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if changed { Text("未保存").font(.caption).foregroundStyle(.orange) }
            }
            Text(info.explanation).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            control.disabled(!enabled || saving)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("当前").foregroundStyle(.tertiary)
                Text(ConfigurationCatalog.valueLabel(schema["value"], key: key)).lineLimit(2).textSelection(.enabled)
                Spacer(minLength: 4)
            }.font(.system(size: 11)).foregroundStyle(.secondary)
            Divider()
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("默认：" + ConfigurationCatalog.valueLabel(builtin, key: key)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                    Text(key).font(.system(size: 9, design: .monospaced)).foregroundStyle(.tertiary).textSelection(.enabled).lineLimit(2)
                }
                Spacer(minLength: 8)
                if saving { ProgressView().controlSize(.small) }
                Button("恢复默认") { commit(reset: true) }.controlSize(.small).disabled(!enabled || saving)
                Button("保存") { commit(reset: false) }.controlSize(.small).buttonStyle(.borderedProminent).disabled(!enabled || saving || !changed)
            }
            if let message { Text(message).font(.caption).foregroundStyle(failed ? Color.orange : Color.secondary).fixedSize(horizontal: false, vertical: true) }
        }.padding(17).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
        .onChange(of: schema["value"]) { _, value in edit = Self.input(value) }
    }
    @ViewBuilder private var control: some View {
        if schema["type"].text == "boolean" {
            Toggle(edit == "true" ? "开启" : "关闭", isOn: Binding(get: { edit == "true" }, set: { edit = $0 ? "true" : "false" })).toggleStyle(.switch).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
        } else if !info.options.isEmpty {
            Picker("设置值", selection: $edit) {
                if !info.options.contains(where: { $0.0 == edit }) { Text(edit.isEmpty ? "未设置" : edit).tag(edit) }
                ForEach(info.options, id: \.0) { Text($0.1).tag($0.0) }
            }.labelsHidden().frame(maxWidth: 340, alignment: .leading)
        } else if ["record", "array"].contains(schema["type"].text) {
            TextEditor(text: $edit).font(.system(size: 11, design: .monospaced)).frame(height: 86).padding(7).background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            Text(schema["type"].text == "array" ? "使用 JSON 数组，例如 [\"名称\"]。" : "使用 JSON 对象，例如 {\"名称\": \"值\"}。").font(.caption).foregroundStyle(.tertiary)
        } else {
            TextField(schema["type"].text == "number" ? "输入数值" : "输入设置值", text: $edit).textFieldStyle(.roundedBorder)
        }
    }
    static func input(_ value: JSON) -> String { value == .null ? "" : value.string ?? value.pretty }
    private func commit(reset: Bool) {
        saving = true; message = nil; failed = false
        Task {
            defer { saving = false }
            do { let result = try await save(edit, reset); edit = Self.input(result.0); message = result.1 }
            catch { failed = true; message = error.localizedDescription + "。请检查取值后重试。" }
        }
    }
}

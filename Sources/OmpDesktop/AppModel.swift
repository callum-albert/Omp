import AppKit
import Combine
import OmpCore
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    let reader = ReaderController()
    let aside = AsideController()
    let aside2 = AsideController()
    let sidebar = SidebarStore()
    let composer = ComposerModel()
    let btw = BtwStore()

    private var rpc = RPCClient()
    @Published var preferences = DesktopPreferences.load()
    @Published var cleaningEmptySessions = false
    @Published var approvalMode = ""
    @Published var isConnected = false
    @Published var isConnecting = false
    @Published var isBusy = false {
        didSet {
            guard oldValue != isBusy else { return }
            reader.setBusy(isBusy)
            if let activeRuntime {
                activeRuntime.isBusy = isBusy
                if !activeRuntime.id.isEmpty { sidebar.runtimeBusy.removeValue(forKey: activeRuntime.id) }
            }
            if isBusy { retireWarmRuntimes() }
        }
    }
    @Published var isTransitioning = false
    var status = "选择项目，开始对话"
    @Published var error: String?
    @Published var notice: String?
    @Published var noticeURL: URL?
    @Published var environment: LaunchEnvironment?
    @Published var modelName = "选择模型"
    @Published var modelProvider = ""
    @Published var modelID = ""
    @Published var thinking = "off"
    @Published var thinkingLevels: [String] = []
    @Published var availableModels: [JSON] = []
    var modelsLoadedAt: Date?
    @Published var commands: [JSON] = []
    @Published var queued: [String] = []
    @Published var todos: JSON = .null
    @Published var subagents: [JSON] = []
    @Published var contextPercent: Double?
    @Published var stats: JSON = .null
    @Published var dialog: UserDialog?
    @Published var formPending = false
    @Published var attachments: [Attachment] = []
    @Published var showingSettings = false
    @Published var showingModels = false
    @Published var showingInspector = false {
        didSet {
            guard !showingInspector else { return }
            secondInspector = false
            fullscreenInspector = nil
        }
    }
    @Published var configuredApprovalMode = ""
    @Published var hideThinking = false
    @Published var toolActivity = "detailed"
    @Published var autoParallel = "off"
    @Published var teamSaving = false
    @Published var displaySettingsLoaded = false
    @Published var displaySettingsSaving = false
    @Published var installedSkills: [JSON] = []
    @Published var installedExtensions: [JSON] = []
    @Published var inventoryError: String?
    @Published var extensionStatuses: [String: String] = [:]
    @Published var extensionWidgets: [String: [String]] = [:]
    @Published var inspectorTab = "start"
    @Published var secondInspector = false {
        didSet { if !secondInspector && fullscreenInspector == 2 { fullscreenInspector = nil } }
    }
    @Published var secondInspectorTab = "start"
    @Published var fullscreenInspector: Int?

    // MARK: - Forwarding accessors backed by SidebarStore / ComposerModel
    var project: String {
        get { sidebar.project }
        set { if sidebar.project != newValue { sidebar.project = newValue } }
    }
    var sessions: [SavedSession] {
        get { sidebar.sessions }
        set { sidebar.sessions = newValue }
    }
    var emptySessions: [SavedSession] {
        get { sidebar.emptySessions }
        set { sidebar.emptySessions = newValue }
    }
    var sessionsLoaded: Bool {
        get { sidebar.sessionsLoaded }
        set { sidebar.sessionsLoaded = newValue }
    }
    var pinned: Set<String> {
        get { sidebar.pinned }
        set { sidebar.pinned = newValue }
    }
    var archived: Set<String> {
        get { sidebar.archived }
        set { sidebar.archived = newValue }
    }
    var archivedProjects: Set<String> {
        get { sidebar.archivedProjects }
        set { sidebar.archivedProjects = newValue }
    }
    var hiddenProjects: Set<String> {
        get { sidebar.hiddenProjects }
        set { sidebar.hiddenProjects = newValue }
    }
    var sessionID: String {
        get { sidebar.activeSessionID }
        set { if sidebar.activeSessionID != newValue { sidebar.activeSessionID = newValue } }
    }
    var pendingSessionID: String? {
        get { sidebar.pendingSessionID }
        set { if sidebar.pendingSessionID != newValue { sidebar.pendingSessionID = newValue } }
    }
    var workspaces: [String] { sidebar.workspaces }
    var draft: String {
        get { composer.draft }
        set { composer.draft = newValue }
    }
    var projectExists: Bool {
        var directory: ObjCBool = false
        return !project.isEmpty && FileManager.default.fileExists(atPath: project, isDirectory: &directory) && directory.boolValue
    }
    var commandCatalog: [JSON] {
        var list = commands
        if !list.contains(where: { $0["name"].text == "btw" }) {
            list.append(.object([
                "name": .string("btw"),
                "description": .string("打开右侧栏，使用 Omp /btw 进行对话"),
                "source": .string("desktop")
            ]))
        }
        return list
    }

    func togglePin(_ id: String) { sidebar.togglePin(id) }
    func toggleArchive(_ id: String) { sidebar.toggleArchive(id) }
    func archiveWorkspace(_ path: String) { sidebar.archiveWorkspace(path) }
    func unarchiveWorkspace(_ path: String) { sidebar.unarchiveWorkspace(path) }
    func hideWorkspace(_ path: String) { sidebar.hideWorkspace(path) }

    var sessionFile = ""
    var sessionName = "新会话"
    var taskStarted: Date?
    var taskFinished: Date?
    private var taskUserIndex: Int?
    private var runMetadata: [String: JSON] = [:]
    var userMessageCount: Int { transcript.messages.filter { $0.message["role"].text == "user" }.count }

    private var configWatcher: Task<Void, Never>?
    private var configStamp = ""
    private var configWatchProject = ""
    private var warmingCwds: Set<String> = []
    private var warmFailures: [String: Date] = [:]
    private var retiringClients: [RPCClient] = []
    private var cachedEnvironment: LaunchEnvironment?
    private var cachedEnvironmentKey = ""

    private var runtimes: [String: SessionRuntime] = [:]
    private var activeRuntime: SessionRuntime?
    private var backgroundWatch: Task<Void, Never>?
    private var transcript = TranscriptStore()
    private var transcriptCache = TranscriptCache(maxEntries: 24, maxBytes: 20 * 1024 * 1024)
    private var uiCache: [String: SessionUIState] = [:]
    private var uiCacheOrder: [String] = []
    private let uiCacheLimit = 24
    private var dialogQueue: [UserDialog] = []
    private var dialogTimeouts: [String: Task<Void, Never>] = [:]
    private var requests: [String: JSON] = [:]
    private var expectedExit = false
    private var contextKey = UUID().uuidString
    private var refreshTask: Task<Void, Never>?
    private var sessionWatch: Task<Void, Never>?
    private var refreshingSessions = false
    private var sessionRoots: [URL] = []
    private var commandOutputs: [JSON] = []

    var isPreview: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--ui-audit") || args.contains("--preview") || args.contains("--renderer-check")
    }
    var canChangeSession: Bool { !isConnecting && !isTransitioning && !isBusy && dialog == nil && !formPending }
    var hasRunningRPC: Bool { rpc.running || runtimes.values.contains { $0.client.running } }

    init() {
        configureActiveCallbacks(rpc)
        reader.onResponse = { [weak self] in self?.respond($0) }
        reader.checkNativeLayout = { [weak self] in if let self { try await DesktopChecks.nativeLayout(model: self) } }
        configureAside(aside, pane: 1)
        configureAside(aside2, pane: 2)
    }

    // MARK: - Config & Inventory (Single-process CLI fetch)

    func officialCLI(_ arguments: [String]) async throws -> JSON {
        guard let env = environment else { throw OmpError("请先连接本机 Omp") }
        return try await OmpCLI.json(executable: env.executable, arguments: arguments, cwd: project, environment: env.variables)
    }

    func refreshDisplaySettings() async {
        guard environment != nil, !isPreview else { return }
        do {
            // One `omp config list --json` replaces four separate `omp config get` subprocesses.
            let all = try await officialCLI(["config", "list"])
            let nextApproval = all["tools.approvalMode"]["value"].text
            let parallelVal = all["task.autoParallel"]["value"].text
            let nextParallel = parallelVal.isEmpty ? "off" : parallelVal
            let nextHideThinking = all["hideThinkingBlock"]["value"].bool
            let nextToolActivity = all["display.toolActivity"]["value"].text
            if configuredApprovalMode != nextApproval { configuredApprovalMode = nextApproval }
            if autoParallel != nextParallel { autoParallel = nextParallel }
            let appearanceChanged = hideThinking != nextHideThinking || toolActivity != nextToolActivity
            hideThinking = nextHideThinking
            toolActivity = nextToolActivity.isEmpty ? "detailed" : nextToolActivity
            displaySettingsLoaded = true
            if appearanceChanged { applyAppearance() }
        } catch {
            self.error = "读取 Omp 显示设置失败：" + error.localizedDescription
        }
    }

    func setDisplaySetting(_ key: String, value: String) async {
        guard ["hideThinkingBlock", "display.toolActivity"].contains(key), !displaySettingsSaving else { return }
        displaySettingsSaving = true; defer { displaySettingsSaving = false }
        do {
            let result = try await officialCLI(["config", "set", key, value])
            await refreshDisplaySettings()
            if result["overriddenBy"] != .null {
                notice = "全局设置已保存，但当前目录或环境有更高优先级配置，界面显示实际生效值。"
            }
        } catch { self.error = error.localizedDescription }
    }

    func setAgentTeam(_ enabled: Bool) async {
        guard !teamSaving else { return }
        teamSaving = true; defer { teamSaving = false }
        do {
            _ = try await officialCLI(["config", "set", "task.autoParallel", enabled ? "on" : "off"])
            await refreshDisplaySettings()
        } catch { self.error = error.localizedDescription }
    }

    func resetDisplaySettings() async {
        guard !displaySettingsSaving else { return }
        displaySettingsSaving = true; defer { displaySettingsSaving = false }
        do {
            _ = try await officialCLI(["config", "reset", "hideThinkingBlock"])
            _ = try await officialCLI(["config", "reset", "display.toolActivity"])
            await refreshDisplaySettings()
        } catch { self.error = error.localizedDescription }
    }

    private func watchConfig() {
        let watchedProject = project
        if configWatcher != nil, configWatchProject == watchedProject { return }
        configWatcher?.cancel()
        configWatchProject = watchedProject
        configStamp = ""
        configWatcher = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled {
                guard let self, self.project == watchedProject else { return }
                if let agent = self.environment?.agentDirectory {
                    let paths = [agent + "/config.yml", agent + "/config.yaml", watchedProject + "/.omp/config.yml", watchedProject + "/.omp/settings.json"]
                    let stamp = paths.map { ((try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate]) as? Date)?.description ?? "" }.joined(separator: ";")
                    if stamp != self.configStamp {
                        self.configStamp = stamp
                        await self.refreshDisplaySettings()
                    }
                }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }

    func loadInventory() async {
        guard let env = environment else { inventoryError = "连接本机 Omp 后可查看。"; return }
        inventoryError = nil
        do {
            async let skills = officialCLI(["skill", "list"])
            async let plugins = officialCLI(["plugin", "list"])
            let result = try await (skills, plugins)
            installedSkills = result.0["skills"].array
            var extensions = result.1["npm"].array + result.1["marketplace"].array
            let roots = [URL(fileURLWithPath: env.agentDirectory).appendingPathComponent("extensions"), URL(fileURLWithPath: project).appendingPathComponent(".omp/extensions")]
            let local: [JSON] = await Task.detached {
                roots.flatMap { root in
                    ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                        .filter { $0.hasDirectoryPath || ["ts", "js", "mjs", "mts"].contains($0.pathExtension) }
                        .map { .object(["name": .string($0.deletingPathExtension().lastPathComponent), "path": .string($0.path), "source": .string("本地扩展目录")]) }
                }
            }.value
            extensions += local; installedExtensions = extensions
        } catch { inventoryError = error.localizedDescription }
    }

    func showRightPanel(_ tab: String = "start") {
        fullscreenInspector = nil
        inspectorTab = tab
        showingInspector = true
    }

    func toggleSecondInspector() {
        if fullscreenInspector != nil { fullscreenInspector = nil }
        if secondInspector {
            secondInspector = false
        } else {
            secondInspectorTab = "start"
            showingInspector = true
            secondInspector = true
        }
    }

    func toggleFullscreen(pane: Int) {
        if fullscreenInspector == pane { fullscreenInspector = nil; return }
        showingInspector = true
        if pane == 2 { secondInspector = true }
        fullscreenInspector = pane
    }

    private func configureAside(_ aside: AsideController, pane: Int) {
        aside.onTab = { [weak self] tab in
            guard let self else { return }
            if pane == 1 { self.inspectorTab = tab } else { self.secondInspectorTab = tab }
            if tab == "btw" { Task { await self.loadBtw() } }
        }
        aside.onAsk = { [weak self] text in
            guard let self else { return }
            let recordID = self.btw.records.first?["id"].text
            Task { await self.askBtw(text, recordID: recordID?.isEmpty == false ? recordID : nil) }
        }
        aside.onCancelBtw = { [weak self] in self?.cancelBtw() }
        aside.onFiles = { [weak self] in
            guard let self else { return }
            if pane == 1 {
                self.inspectorTab = "files"
                self.showingInspector = true
            } else {
                self.secondInspectorTab = "files"
                self.showingInspector = true
                self.secondInspector = true
            }
        }
        aside.detailsProvider = { [weak self] in self?.asideDetails ?? .empty }
    }

    func suspendWarmProcesses() { stopWarmRuntimes() }

    var asideDetails: SidebarDetails {
        let phases: [SidebarDetails.Phase] = todos.array.compactMap { phase in
            let name = phase["name"].text
            let tasks: [SidebarDetails.Task] = phase["tasks"].array.map {
                .init(content: $0["content"].text, status: $0["status"].text)
            }
            return name.isEmpty && tasks.isEmpty ? nil : .init(name: name, tasks: tasks)
        }
        let agents: [SidebarDetails.Agent] = subagents.map {
            .init(name: $0["agent"].string ?? $0["name"].string ?? $0["id"].text, status: $0["status"].text)
        }
        return SidebarDetails(model: modelName, provider: modelProvider, contextPercent: contextPercent,
                              sessionID: sessionID, project: project, todos: phases, subagents: agents,
                              stats: stats == .null ? "" : stats.pretty)
    }

    // MARK: - Task Timing & /btw

    func beginTask() {
        guard taskStarted == nil || taskFinished != nil else { return }
        taskStarted = Date(); taskFinished = nil; taskUserIndex = max(0, userMessageCount - 1)
        publishRun()
    }

    func finishTask() {
        guard taskStarted != nil, taskFinished == nil else { return }
        taskFinished = Date(); publishRun()
    }

    private func publishRun() {
        guard let start = taskStarted, let index = taskUserIndex else { return }
        let users = transcript.messages.filter { $0.message["role"].text == "user" }
        let timestamp = users.indices.contains(index) ? users[index].message["timestamp"] : .null
        runMetadata[String(index)] = .object([
            "sent": .number(start.timeIntervalSince1970 * 1000),
            "timestamp": timestamp,
            "elapsed": .number((taskFinished ?? Date()).timeIntervalSince(start)),
            "finished": .bool(taskFinished != nil)
        ])
        reader.setRuns(runMetadata)
        if !sessionID.isEmpty, let data = try? JSON.object(runMetadata).encoded() {
            UserDefaults.standard.set(data, forKey: "desktop.runs." + sessionID)
        }
    }

    private func loadSavedRuns(for id: String) -> [String: JSON] {
        guard !id.isEmpty, let data = UserDefaults.standard.data(forKey: "desktop.runs." + id),
              let value = try? JSON.decodeFast(data) else { return [:] }
        return value.object ?? [:]
    }

    func loadBtw() async {
        guard isConnected else { return }
        do {
            let id = sessionID
            let result = try await rpc.request("get_btw_history")
            if sessionID == id {
                btw.records = result["records"].array
                if btw.messages.isEmpty { seedBtwMessages() }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func seedBtwMessages() {
        var messages: [BtwMessage] = []
        func append(_ record: JSON, recordID: String, suffix: String, followUp: Bool) {
            let question = record["question"].text
            let answer = record["answer"].text
            let error = record["error"].string
            let status = record["status"].text
            let running = status == "running" && answer.isEmpty
            let started = record["createdAt"].number.map { Date(timeIntervalSince1970: $0 / 1000) }
            let updated = record["updatedAt"].number.map { Date(timeIntervalSince1970: $0 / 1000) }
            let model = record["model"]["name"].string ?? record["model"].string ?? (modelName.isEmpty ? nil : modelName)
            if !question.isEmpty {
                messages.append(BtwMessage(id: recordID + suffix + "-q", role: "user", text: question, error: nil, running: false))
            }
            if !answer.isEmpty || error != nil || running {
                messages.append(BtwMessage(id: recordID + suffix + "-a", role: "assistant", text: answer, error: error, running: running, model: model, startedAt: started, finishedAt: running ? nil : updated, recordID: recordID, followUp: followUp))
            }
        }
        for (index, record) in btw.records.reversed().enumerated() {
            let recordID = record["id"].text.isEmpty ? "btw-\(index)" : record["id"].text
            append(record, recordID: recordID, suffix: "-main", followUp: false)
            for (followIndex, follow) in record["followUps"].array.enumerated() {
                append(follow, recordID: recordID, suffix: "-follow-\(followIndex)", followUp: true)
            }
        }
        btw.messages = messages
    }

    private func applyBtwRecord(_ record: JSON) {
        upsertBtw(record)
        guard let index = btw.messages.lastIndex(where: { $0.role == "assistant" && $0.running }) else { return }
        let followUps = record["followUps"].array
        let source = btw.messages[index].followUp && !followUps.isEmpty ? (followUps.last ?? record) : record
        let answer = source["answer"].text
        let status = source["status"].text
        btw.messages[index].text = answer
        btw.messages[index].error = source["error"].string
        btw.messages[index].running = status == "running" && answer.isEmpty
        if btw.messages[index].recordID == nil { btw.messages[index].recordID = record["id"].text.isEmpty ? nil : record["id"].text }
        if let start = source["createdAt"].number { btw.messages[index].startedAt = Date(timeIntervalSince1970: start / 1000) }
        if !btw.messages[index].running, let updated = source["updatedAt"].number { btw.messages[index].finishedAt = Date(timeIntervalSince1970: updated / 1000) }
        if let model = record["model"]["name"].string ?? record["model"].string { btw.messages[index].model = model }
    }

    private func applyBtwDelta(_ recordID: String, _ delta: String) {
        let runningFollowUp = btw.messages.last(where: { $0.role == "assistant" && $0.running })?.followUp == true
        if let index = btw.records.firstIndex(where: { $0["id"].text == recordID }) {
            var record = btw.records[index].object ?? [:]
            let now = Date().timeIntervalSince1970 * 1000
            if runningFollowUp, var followUps = record["followUps"]?.array, !followUps.isEmpty {
                var last = followUps.removeLast().object ?? [:]
                if last["status"] == .null { last["status"] = .string("running") }
                last["answer"] = .string((last["answer"]?.text ?? "") + delta)
                last["updatedAt"] = .number(now)
                followUps.append(.object(last)); record["followUps"] = .array(followUps)
            } else {
                if record["status"] == .null { record["status"] = .string("running") }
                record["answer"] = .string((record["answer"]?.text ?? "") + delta)
            }
            record["updatedAt"] = .number(now)
            btw.records[index] = .object(record)
        }
        guard let index = btw.messages.lastIndex(where: { $0.role == "assistant" && $0.running }) else { return }
        btw.messages[index].text += delta
        if btw.messages[index].recordID == nil { btw.messages[index].recordID = recordID }
    }

    func askBtw(_ question: String, recordID: String? = nil) async {
        let value = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, !value.isEmpty else { return }
        let userID = "btw-user-" + UUID().uuidString
        let answerID = "btw-answer-" + UUID().uuidString
        btw.messages.append(BtwMessage(id: userID, role: "user", text: value, error: nil, running: false))
        btw.messages.append(BtwMessage(id: answerID, role: "assistant", text: "", error: nil, running: true, model: modelName, startedAt: Date(), followUp: recordID != nil))
        do {
            var fields: [String: JSON] = ["question": .string(value)]
            if let recordID, !recordID.isEmpty { fields["recordId"] = .string(recordID) }
            let result = try await rpc.request("btw", fields, timeout: 60)
            applyBtwRecord(result["record"])
        } catch {
            if let index = btw.messages.firstIndex(where: { $0.id == answerID }) {
                btw.messages[index].error = error.localizedDescription
                btw.messages[index].running = false
                btw.messages[index].finishedAt = Date()
            }
        }
    }

    func cancelBtw() {
        Task {
            do {
                _ = try await rpc.request("btw_cancel")
                if let index = btw.messages.lastIndex(where: { $0.running }) {
                    btw.messages[index].running = false
                    btw.messages[index].finishedAt = Date()
                    if btw.messages[index].text.isEmpty { btw.messages[index].text = "已停止" }
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func upsertBtw(_ record: JSON) {
        guard !record["id"].text.isEmpty else { return }
        if let i = btw.records.firstIndex(where: { $0["id"] == record["id"] }) { btw.records[i] = record }
        else { btw.records.insert(record, at: 0) }
    }

    func clearSession(_ session: SavedSession) async {
        await restore(session); guard sessionID == session.id, canChangeSession else { return }
        do { _ = try await rpc.request("clear_context"); resetTranscript(); try await refreshStateAndHistory(); await refreshSessions() }
        catch { self.error = error.localizedDescription }
    }

    // MARK: - Runtime Lifecycle & Smart Cross-Workspace Warm Pool

    private func configureActiveCallbacks(_ client: RPCClient) {
        client.onEvent = { [weak self] in self?.receive($0) }
        client.onExit = { [weak self, weak client] reason in
            guard let self, let client, self.rpc === client else { return }
            self.finishTask(); self.isConnected = false; self.isBusy = false
            self.completeRunsIfIdle()
            if let runtime = self.activeRuntime, runtime.client === client { self.runtimes.removeValue(forKey: runtime.id) }
            self.status = "Omp 已断开"
            self.clearDialogs()
            if !self.expectedExit { self.error = reason }
        }
    }

    private func configureBackgroundCallbacks(_ runtime: SessionRuntime) {
        runtime.client.onEvent = { [weak self, weak runtime] event in
            guard let self, let runtime else { return }
            self.receiveBackground(event, runtime: runtime)
        }
        runtime.client.onExit = { [weak self, weak runtime] reason in
            Task { @MainActor in
                guard let self, let runtime else { return }
                self.finishRuns(for: runtime.id)
                if !runtime.intentionalStop, !self.expectedExit {
                    if runtime.warmWorkspace { self.warmFailures[self.workspaceKey(runtime.project)] = Date() }
                    let message = reason.isEmpty ? "后台 Omp 进程已退出。" : "后台 Omp 已断开：\(reason)"
                    runtime.lastError = message
                    self.sidebar.runtimeAlerts[runtime.id] = true
                    self.sidebar.setPersistedAlert(message, for: runtime.id)
                }
                self.removeRuntime(runtime)
            }
        }
    }

    private func ensureEnvironment() async throws -> LaunchEnvironment {
        let key = "\(preferences.executable)|\(preferences.profile)|\(preferences.inheritShell)"
        if let cachedEnvironment, cachedEnvironmentKey == key { return cachedEnvironment }
        let env = try await LaunchEnvironment.discover(executablePath: preferences.executable, profile: preferences.profile, inheritShell: preferences.inheritShell)
        cachedEnvironment = env; cachedEnvironmentKey = key
        return env
    }

    func isSessionBusy(_ id: String) -> Bool {
        if id == sessionID { return isBusy }
        return sidebar.runtimeBusy[id] ?? runtimes[id]?.isBusy ?? false
    }
    func isSessionPendingUI(_ id: String) -> Int { sidebar.runtimePendingUI[id] ?? 0 }
    func isSessionAlert(_ id: String) -> Bool {
        if id == sessionID { return false }
        if sidebar.runtimeAlerts[id] ?? false { return true }
        if let ui = uiCache[id], ui.notice != nil || ui.lastError != nil { return true }
        return sidebar.persistedAlerts.contains(id)
    }

    private func updateRuntimeBusy(_ id: String, _ busy: Bool) {
        guard sidebar.runtimeBusy[id] != busy else { return }
        sidebar.runtimeBusy[id] = busy
    }

    private func updateRuntimePending(_ runtime: SessionRuntime) {
        let blocking = Set(["confirm", "select", "input", "editor", "ask", "form"])
        let count = runtime.pendingUI.filter { blocking.contains($0["method"].text) }.count
        if count > 0 { sidebar.runtimePendingUI[runtime.id] = count }
        else { sidebar.runtimePendingUI.removeValue(forKey: runtime.id) }
    }

    private func adoptActiveRuntime() {
        let runtime: SessionRuntime
        if let existing = activeRuntime {
            runtime = existing
            runtime.file = sessionFile; runtime.name = sessionName; runtime.project = project; runtime.isBusy = isBusy
            runtime.approvalMode = approvalMode
        } else {
            runtime = SessionRuntime(client: rpc, id: sessionID, file: sessionFile, project: project, isBusy: isBusy, name: sessionName)
            runtime.approvalMode = approvalMode
            activeRuntime = runtime
        }
        if !sessionID.isEmpty { runtimes[sessionID] = runtime }
    }

    private func beginRuntime(session: SavedSession?, cwd: String) async throws -> SessionRuntime {
        let env = try await ensureEnvironment()
        let client = RPCClient()
        let runtime = SessionRuntime(client: client, id: session?.id ?? "pending-\(UUID().uuidString)", file: session?.path ?? "", project: cwd, isBusy: false, name: session?.title ?? "新会话")
        runtime.approvalMode = approvalMode
        if let id = session?.id, let ui = uiCache[id] { applyUI(ui, to: runtime) }
        configureBackgroundCallbacks(runtime)
        var arguments = approvalMode.isEmpty ? [] : ["--approval-mode", approvalMode]
        if let session { arguments += ["--resume", session.path] }
        try await client.start(executable: env.executable, cwd: cwd, environment: env.variables, arguments: arguments)
        if let id = session?.id { runtimes[id] = runtime }
        return runtime
    }

    private func suspendActiveUI(into runtime: SessionRuntime) {
        runtime.isBusy = isBusy; runtime.file = sessionFile; runtime.name = sessionName; runtime.project = project
        runtime.approvalMode = approvalMode
        runtime.draft = draft; runtime.attachments = attachments
        runtime.extensionStatuses = extensionStatuses; runtime.extensionWidgets = extensionWidgets
        runtime.notice = notice; runtime.noticeURL = noticeURL; runtime.lastError = error
        sidebar.runtimeAlerts[runtime.id] = (notice != nil || error != nil)
        if let error { sidebar.setPersistedAlert(error, for: runtime.id) }
        runtime.idleSince = isBusy ? nil : Date()
        var ordered: [String] = []
        if let dialog { ordered.append(dialog.id) }
        ordered += dialogQueue.map(\.id)
        ordered += requests.keys.filter { !ordered.contains($0) }
        for id in ordered { if let request = requests[id] { runtime.pendingUI.append(request) } }
        updateRuntimePending(runtime)
        storeUI(snapshotUI(), id: runtime.id)
        clearDialogs()
    }

    private func resumeUI(for runtime: SessionRuntime) {
        let pending = runtime.pendingUI
        runtime.pendingUI = []
        updateRuntimePending(runtime)
        for event in pending { receiveUI(event) }
    }

    private func snapshotUI() -> SessionUIState {
        SessionUIState(draft: draft, attachments: attachments, notice: notice, noticeURL: noticeURL, lastError: error)
    }

    private func uiState(from runtime: SessionRuntime) -> SessionUIState {
        SessionUIState(draft: runtime.draft, attachments: runtime.attachments, notice: runtime.notice, noticeURL: runtime.noticeURL, lastError: runtime.lastError)
    }

    private func storeUI(_ ui: SessionUIState, id: String) {
        guard !id.isEmpty else { return }
        uiCache[id] = ui
        uiCacheOrder.removeAll { $0 == id }; uiCacheOrder.append(id)
        while uiCacheOrder.count > uiCacheLimit { uiCache.removeValue(forKey: uiCacheOrder.removeFirst()) }
    }

    private func applyUI(_ ui: SessionUIState?) {
        draft = ui?.draft ?? ""; attachments = ui?.attachments ?? []
        notice = ui?.notice; noticeURL = ui?.noticeURL; error = ui?.lastError
    }

    private func applyUI(_ ui: SessionUIState?, to runtime: SessionRuntime) {
        runtime.draft = ui?.draft ?? ""; runtime.attachments = ui?.attachments ?? []
        runtime.notice = ui?.notice; runtime.noticeURL = ui?.noticeURL; runtime.lastError = ui?.lastError
    }

    private func sameDirectory(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        return workspaceKey(a) == workspaceKey(b)
    }

    private func workspaceKey(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func warmIsUsable(_ runtime: SessionRuntime) -> Bool {
        runtime.warmWorkspace && runtime.client.running && !runtime.isBusy
            && runtime.pendingUI.isEmpty && runtime.approvalMode == approvalMode
    }

    private func warmRuntime(for cwd: String) -> SessionRuntime? {
        guard !cwd.isEmpty else { return nil }
        return runtimes.values.first { $0.id != sessionID && sameDirectory($0.project, cwd) && warmIsUsable($0) }
    }

    private func discardUnusableWarms(for cwd: String) {
        for runtime in Array(runtimes.values) where runtime.warmWorkspace && sameDirectory(runtime.project, cwd) && !warmIsUsable(runtime) {
            if !runtime.pendingUI.isEmpty { warmFailures[workspaceKey(cwd)] = Date() }
            stopAndRemoveWarm(runtime)
        }
    }

    private func stopAndRemoveWarm(_ runtime: SessionRuntime) {
        removeRuntime(runtime)
        runtime.intentionalStop = true
        if runtime.client.running {
            retiringClients.append(runtime.client)
            Task { [weak self] in
                _ = await runtime.client.stop()
                self?.retiringClients.removeAll { $0 === runtime.client }
            }
        }
        if !runtime.file.isEmpty { discardWarmSessionFile(runtime.file) }
    }

    private func startWarmRuntime(for cwd: String) async {
        guard !isPreview, isConnected, !expectedExit, !cwd.isEmpty else { return }
        let key = workspaceKey(cwd)
        if let failedAt = warmFailures[key], Date().timeIntervalSince(failedAt) < 45 { return }
        guard warmRuntime(for: cwd) == nil, !warmingCwds.contains(key) else { return }
        warmingCwds.insert(key)
        defer { warmingCwds.remove(key) }
        let env: LaunchEnvironment
        do { env = try await ensureEnvironment() } catch { return }
        let client = RPCClient()
        let runtime = SessionRuntime(client: client, id: "warm-" + UUID().uuidString, file: "", project: cwd, isBusy: false, name: "新会话")
        runtime.approvalMode = approvalMode
        runtime.warmWorkspace = true
        runtime.idleSince = Date()
        configureBackgroundCallbacks(runtime)
        do {
            let arguments = approvalMode.isEmpty ? [] : ["--approval-mode", approvalMode]
            try await client.start(executable: env.executable, cwd: cwd, environment: env.variables, arguments: arguments)
        } catch {
            warmFailures[key] = Date()
            _ = await client.stop()
            return
        }
        if expectedExit || !NSApplication.shared.isActive {
            runtime.intentionalStop = true
            _ = await client.stop()
            return
        }
        runtimes[runtime.id] = runtime
        warmFailures.removeValue(forKey: key)
        if let state = try? await client.request("get_state", timeout: 10) {
            let resolvedID = state["sessionId"].text
            if runtime.warmWorkspace, runtime.client === client, runtime.id.hasPrefix("warm-"), !resolvedID.isEmpty,
               runtimes[runtime.id] === runtime {
                runtimes.removeValue(forKey: runtime.id)
                runtime.id = resolvedID
                runtime.file = state["sessionFile"].text
                runtime.name = state["sessionName"].string ?? runtime.name
                runtime.project = cwd
                runtimes[resolvedID] = runtime
                runtime.idleSince = Date()
            }
        }
    }

    /// Smart cross-workspace warm pool:
    /// Same-workspace idle switches ALREADY reuse the active RPC via `switch_session`,
    /// so warming the *current* workspace wastes RAM. Instead, keep at most 2 warm
    /// runtimes for the top OTHER visible workspaces so cross-cwd switches also hit
    /// `switch_session` instead of cold process launch.
    private func ensureWorkspaceWarps() {
        guard !isPreview, isConnected, !expectedExit else { return }
        if !NSApplication.shared.isActive || isBusy { stopWarmRuntimes(); return }
        let otherTargets = Array(sidebar.workspaces.filter { !sameDirectory($0, project) }.prefix(2))
        let targetKeys = Set(otherTargets.map(workspaceKey))
        for runtime in Array(runtimes.values) where runtime.warmWorkspace {
            if !targetKeys.contains(workspaceKey(runtime.project)) || !warmIsUsable(runtime) {
                stopAndRemoveWarm(runtime)
            }
        }
        for cwd in otherTargets {
            discardUnusableWarms(for: cwd)
            guard warmRuntime(for: cwd) == nil else { continue }
            Task { [weak self] in await self?.startWarmRuntime(for: cwd) }
        }
    }

    private func removeRuntime(_ runtime: SessionRuntime) {
        if runtimes[runtime.id] === runtime { runtimes.removeValue(forKey: runtime.id) }
        sidebar.runtimeBusy.removeValue(forKey: runtime.id)
        sidebar.runtimePendingUI.removeValue(forKey: runtime.id)
        sidebar.runtimeAlerts.removeValue(forKey: runtime.id)
    }

    private func prepareWarmRuntime(_ warm: SessionRuntime, for session: SavedSession) async throws {
        let oldFile = warm.file
        let result: JSON
        do {
            result = try await warm.client.request("switch_session", ["sessionPath": .string(session.path)], timeout: 20)
        } catch {
            stopAndRemoveWarm(warm)
            throw error
        }
        if result["cancelled"].bool { throw OmpError("扩展取消了会话切换。") }
        removeRuntime(warm)
        warm.id = session.id; warm.file = session.path; warm.name = session.title; warm.project = session.cwd
        warm.isBusy = false; warm.idleSince = nil; warm.warmWorkspace = false
        warm.notice = nil; warm.noticeURL = nil; warm.lastError = nil
        warm.pendingUI.removeAll()
        applyUI(uiCache[session.id], to: warm)
        runtimes[session.id] = warm
        sidebar.runtimeAlerts.removeValue(forKey: session.id)
        if !oldFile.isEmpty { discardWarmSessionFile(oldFile) }
    }

    private func prepareWarmRuntimeForNewSession(_ warm: SessionRuntime) {
        removeRuntime(warm)
        warm.isBusy = false; warm.idleSince = nil; warm.warmWorkspace = false; warm.pendingUI.removeAll()
        runtimes[warm.id] = warm
    }

    private func discardWarmSessionFile(_ path: String) {
        guard !path.isEmpty else { return }
        let file = URL(fileURLWithPath: path)
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
            let companion = file.deletingPathExtension()
            if FileManager.default.fileExists(atPath: companion.path) {
                try? FileManager.default.trashItem(at: companion, resultingItemURL: nil)
            }
        }
    }

    private func retireDetachedIfIdle(_ old: SessionRuntime) {
        guard old !== activeRuntime, !old.isBusy, old.pendingUI.isEmpty,
              !old.intentionalStop, old.client.running else { return }
        removeRuntime(old)
        old.intentionalStop = true
        retiringClients.append(old.client)
        Task { [weak self] in
            _ = await old.client.stop()
            self?.retiringClients.removeAll { $0 === old.client }
        }
    }

    private func stopWarmRuntimes() {
        for runtime in Array(runtimes.values) where runtime.warmWorkspace {
            stopAndRemoveWarm(runtime)
        }
    }

    private func retireWarmRuntimes() {
        stopWarmRuntimes()
        ensureWorkspaceWarps()
    }

    // MARK: - Run Completion & Background Event Handling

    private func completeRunsIfIdle() {
        guard !isBusy else { return }
        var changed = false
        for (key, value) in runMetadata {
            var run = value.object ?? [:]
            guard run["finished"]?.bool == false, let sent = run["sent"]?.number else { continue }
            run["finished"] = .bool(true)
            run["elapsed"] = .number(max(0, Date().timeIntervalSince1970 - sent / 1000))
            runMetadata[key] = .object(run); changed = true
        }
        if changed {
            reader.setRuns(runMetadata)
            if !sessionID.isEmpty, let data = try? JSON.object(runMetadata).encoded() {
                UserDefaults.standard.set(data, forKey: "desktop.runs." + sessionID)
            }
        }
    }

    private func finishRuns(for id: String) {
        guard !id.isEmpty else { return }
        let key = "desktop.runs." + id
        guard let data = UserDefaults.standard.data(forKey: key), var runs = try? JSON.decodeFast(data).object else { return }
        var changed = false
        for (index, value) in runs {
            var run = value.object ?? [:]
            guard run["finished"]?.bool == false, let sent = run["sent"]?.number else { continue }
            run["finished"] = .bool(true)
            run["elapsed"] = .number(max(0, Date().timeIntervalSince1970 - sent / 1000))
            runs[index] = .object(run); changed = true
        }
        if changed, let encoded = try? JSON.object(runs).encoded() { UserDefaults.standard.set(encoded, forKey: key) }
    }

    private func receiveBackground(_ event: JSON, runtime: SessionRuntime) {
        switch event["type"].text {
        case "agent_start":
            runtime.isBusy = true; runtime.idleSince = nil; updateRuntimeBusy(runtime.id, true)
        case "session_settled":
            runtime.isBusy = false; runtime.idleSince = Date(); updateRuntimeBusy(runtime.id, false)
            finishRuns(for: runtime.id)
        case "prompt_result":
            if event["status"].text == "error" {
                runtime.lastError = event["error"]["message"].string ?? event["error"].string ?? "Omp 执行失败（未返回错误说明）"
                sidebar.runtimeAlerts[runtime.id] = true
                if let error = runtime.lastError { sidebar.setPersistedAlert(error, for: runtime.id) }
            }
            if event["sessionSettled"].bool {
                runtime.isBusy = false; runtime.idleSince = Date(); updateRuntimeBusy(runtime.id, false)
                finishRuns(for: runtime.id)
            }
        case "extension_ui_request":
            let blocking = Set(["confirm", "select", "input", "editor", "ask", "form"])
            if blocking.contains(event["method"].text) {
                runtime.pendingUI.append(event); updateRuntimePending(runtime)
            } else {
                applyBackgroundUI(event, runtime: runtime)
            }
        case "notice":
            if event["level"].text == "error" {
                runtime.lastError = event["message"].text; sidebar.runtimeAlerts[runtime.id] = true
                sidebar.setPersistedAlert(event["message"].text, for: runtime.id)
            } else { runtime.notice = event["message"].text; sidebar.runtimeAlerts[runtime.id] = true }
        case "extension_error":
            runtime.lastError = "扩展错误：" + event["error"].text
            sidebar.runtimeAlerts[runtime.id] = true
            sidebar.setPersistedAlert(runtime.lastError ?? "扩展错误", for: runtime.id)
        default: break
        }
    }

    private func applyBackgroundUI(_ event: JSON, runtime: SessionRuntime) {
        switch event["method"].text {
        case "notify":
            runtime.notice = event["message"].text; sidebar.runtimeAlerts[runtime.id] = true
        case "setStatus":
            let key = event["statusKey"].text
            if let text = event["statusText"].string {
                let value = Self.stripANSI(text)
                if runtime.extensionStatuses[key] != value { runtime.extensionStatuses[key] = value }
            } else { runtime.extensionStatuses.removeValue(forKey: key) }
        case "setWidget":
            let key = event["widgetKey"].text
            if event["widgetLines"] == .null { runtime.extensionWidgets.removeValue(forKey: key) }
            else {
                let value = event["widgetLines"].array.compactMap(\.string).map(Self.stripANSI)
                if runtime.extensionWidgets[key] != value { runtime.extensionWidgets[key] = value }
            }
        case "setTitle": runtime.name = event["title"].text
        case "set_editor_text": runtime.draft = event["text"].text
        case "open_url":
            let text = event["launchUrl"].string ?? event["url"].text
            runtime.noticeURL = URL(string: text)
            runtime.notice = event["instructions"].string ?? "Omp 请求在浏览器中继续登录。"
            sidebar.runtimeAlerts[runtime.id] = true
        case "cancel":
            let target = event["targetId"].text
            runtime.pendingUI.removeAll { $0["id"].text == target }
            updateRuntimePending(runtime)
        default: break
        }
    }

    // MARK: - Startup, Connection & Project Opening

    func start() async {
        applyAppearance()
        if isPreview {
            loadPreview()
            if ProcessInfo.processInfo.arguments.contains("--renderer-check") { checkPresentationEvents() }
            let arguments = ProcessInfo.processInfo.arguments
            if (arguments.contains("--renderer-check") || arguments.contains("--ui-audit")),
               let index = arguments.firstIndex(of: "--lifecycle-fixture"), arguments.indices.contains(index + 1) {
                do {
                    try await rpc.start(executable: arguments[index + 1], cwd: FileManager.default.temporaryDirectory.path, environment: ProcessInfo.processInfo.environment)
                    isConnected = true
                } catch { fputs("FAIL lifecycle fixture: \(error.localizedDescription)\n", stderr); exit(1) }
            }
            return
        }
        await connect()
        startSessionWatch()
        startBackgroundWatch()
    }

    func connect(loadHistory: Bool = true, resume: String? = nil) async {
        guard !isConnecting, !isTransitioning else { return }
        isConnecting = true; error = nil; status = "正在连接本机 Omp…"
        defer { isConnecting = false }
        do {
            let env = try await ensureEnvironment()
            environment = env; sessionRoots = env.sessionRoots
            if loadHistory { await refreshSessions() }
            if !projectExists {
                project = sessions.first(where: {
                    var directory: ObjCBool = false
                    return FileManager.default.fileExists(atPath: $0.cwd, isDirectory: &directory) && directory.boolValue
                })?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
                UserDefaults.standard.set(project, forKey: "desktop.project")
            }
            extensionStatuses = [:]; extensionWidgets = [:]; watchConfig()
            resetTranscript(preservingReader: true)
            var arguments = approvalMode.isEmpty ? [] : ["--approval-mode", approvalMode]
            if let resume { arguments += ["--resume", resume] }
            expectedExit = false
            try await rpc.start(executable: env.executable, cwd: project, environment: env.variables, arguments: arguments, replacing: rpc.running || rpc.hasProcess)
            isConnected = true
            if loadHistory { try await refreshStateAndHistory() }
            async let subscription: JSON = rpc.request("set_subagent_subscription", ["level": .string("progress")])
            async let catalog: JSON = rpc.request("get_available_commands")
            _ = try await subscription
            commands = try await catalog["commands"].array
            adoptActiveRuntime()
            if loadHistory { await refreshSessions(); status = "就绪" }
            ensureWorkspaceWarps()
        } catch {
            self.error = error.localizedDescription; status = "连接失败"; isConnected = rpc.running
            await refreshSessions()
        }
    }

    func chooseProject() {
        guard pendingSessionID == nil else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.prompt = "打开项目"; panel.message = "Omp 将在这个文件夹中工作，并读取该项目原有配置。"
        if !project.isEmpty { panel.directoryURL = URL(fileURLWithPath: project) }
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await self?.openProject(url.path) }
        }
    }

    func openProject(_ path: String, loadHistory: Bool = true, resume: String? = nil) async {
        _ = loadHistory
        guard pendingSessionID == nil, !isTransitioning, path != project || !isConnected else { return }
        pendingSessionID = "project-\(UUID().uuidString)"
        defer { pendingSessionID = nil }
        sidebar.unhideWorkspace(path)
        cacheCurrentTranscript()
        let target = resume.flatMap { SessionIndex.read(URL(fileURLWithPath: $0)) }
        let previousMessages = transcript.messages, previousRuns = runMetadata
        let previousContext = contextKey, previousName = sessionName
        let warm = warmRuntime(for: path)
        isTransitioning = true
        let detachedOld = detachActiveForSwitch()
        var previewShown = false
        if let target {
            if let cached = transcriptCache.get(target.id) {
                reader.reset(cached.messages, context: previousContext + "-preview-" + UUID().uuidString, runs: cached.runs, busy: false)
                previewShown = true
            } else if let tail = await SessionIndex.readTailPreview(path: target.path) {
                let savedRuns = loadSavedRuns(for: target.id)
                reader.reset(tail.messages, context: previousContext + "-tail-" + UUID().uuidString, runs: savedRuns, busy: false)
                previewShown = true
            }
            sessionName = target.title
        } else {
            reader.reset([], context: previousContext + "-new-" + UUID().uuidString, runs: [:], busy: false)
            previewShown = true
        }
        reader.beginSessionTransition(); defer { reader.endSessionTransition() }
        do {
            let runtime: SessionRuntime
            if let warm {
                if let target { try await prepareWarmRuntime(warm, for: target) }
                else { prepareWarmRuntimeForNewSession(warm) }
                runtime = warm
            } else {
                runtime = try await beginRuntime(session: target, cwd: path)
            }
            try await activate(runtime)
            if let detachedOld { retireDetachedIfIdle(detachedOld) }
            ensureWorkspaceWarps()
        } catch {
            isTransitioning = false
            sessionName = previousName
            if let detachedOld, detachedOld.client.running { await reattachActive(detachedOld) }
            else if previewShown { restorePreview(previousMessages, runs: previousRuns, context: previousContext) }
            self.error = error.localizedDescription
        }
    }

    // MARK: - 3-Tier Millisecond Session Switching

    private func activate(_ runtime: SessionRuntime) async throws {
        refreshTask?.cancel(); refreshTask = nil
        let previousActive = activeRuntime
        if let old = activeRuntime, old !== runtime {
            old.isBusy = isBusy; old.file = sessionFile; old.name = sessionName; old.project = project
            cacheCurrentTranscript()
            suspendActiveUI(into: old)
            old.client.onEvent = nil; old.client.onExit = nil
            configureBackgroundCallbacks(old)
            sidebar.runtimeBusy[old.id] = old.isBusy
        }
        activeRuntime = runtime
        runtime.idleSince = nil
        rpc = runtime.client
        configureActiveCallbacks(rpc)
        let env = try await ensureEnvironment()
        environment = env; sessionRoots = env.sessionRoots
        project = runtime.project; UserDefaults.standard.set(project, forKey: "desktop.project")
        sessionID = runtime.id; sessionFile = runtime.file; sessionName = runtime.name
        approvalMode = runtime.approvalMode
        isConnected = true
        watchConfig()
        resetTranscript(preservingReader: true)
        sessionID = runtime.id; sessionName = runtime.name; sessionFile = runtime.file
        draft = runtime.draft; attachments = runtime.attachments
        extensionStatuses.merge(runtime.extensionStatuses) { _, new in new }
        extensionWidgets.merge(runtime.extensionWidgets) { _, new in new }
        isBusy = runtime.isBusy
        let persistedAlert = sidebar.consumePersistedAlert(for: runtime.id)
        notice = runtime.notice; noticeURL = runtime.noticeURL; error = runtime.lastError ?? persistedAlert
        sidebar.runtimeAlerts.removeValue(forKey: runtime.id)
        runtime.notice = nil; runtime.noticeURL = nil; runtime.lastError = nil
        reader.endSessionTransition()
        isTransitioning = true
        do { try await refreshStateAndHistory() }
        catch {
            isTransitioning = false
            throw error
        }
        runtime.isBusy = isBusy
        completeRunsIfIdle()
        sidebar.runtimePendingUI.removeValue(forKey: runtime.id)
        resumeUI(for: runtime)
        isTransitioning = false
        status = isBusy ? "Omp 正在工作…" : "就绪"
        if let previousActive, previousActive !== runtime { retireDetachedIfIdle(previousActive) }
        ensureWorkspaceWarps()
        let token = contextKey, targetRPC = rpc
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = try? await self.rpc.request("set_subagent_subscription", ["level": .string("progress")])
            if let catalog = try? await self.rpc.request("get_available_commands"), token == self.contextKey, self.rpc === targetRPC {
                self.commands = catalog["commands"].array
            }
        }
        Task { await refreshSessions() }
    }

    private func canFastSwitch(_ session: SavedSession) -> Bool {
        let old = activeRuntime
        return isConnected && !isBusy && !isTransitioning
            && dialog == nil && !formPending && dialogQueue.isEmpty && requests.isEmpty && queued.isEmpty
            && (old?.client.running ?? false) && old?.id == sessionID
            && sameDirectory(session.cwd, project) && sameDirectory(old?.project ?? "", session.cwd)
    }

    /// Same-directory idle switch inside the already-running Omp RPC.
    /// Preview (from LRU cache or bounded JSONL tail) is painted immediately;
    /// `switch_session` + authoritative reconciliation runs seamlessly without flash.
    @discardableResult
    private func fastSwitchSession(_ session: SavedSession, preview: ([TranscriptMessage], [String: JSON])?) async -> Bool {
        guard canFastSwitch(session), let old = activeRuntime else { return false }
        isTransitioning = true
        refreshTask?.cancel(); refreshTask = nil
        cacheCurrentTranscript()
        let oldID = old.id
        let oldUI = snapshotUI()
        storeUI(oldUI, id: oldID)
        sidebar.runtimeAlerts[oldID] = (oldUI.notice != nil || oldUI.lastError != nil)
        let targetUI = uiCache[session.id]
        let previousMessages = transcript.messages, previousRuns = runMetadata
        let previousContext = contextKey, previousName = sessionName

        if let preview {
            reader.reset(preview.0, context: previousContext + "-preview-" + UUID().uuidString, runs: preview.1, busy: false)
        }
        sessionName = session.title
        reader.beginSessionTransition(); defer { reader.endSessionTransition() }
        applyUI(targetUI)

        do {
            let result = try await rpc.request("switch_session", ["sessionPath": .string(session.path)], timeout: 20)
            guard !result["cancelled"].bool else {
                isTransitioning = false; sessionName = previousName
                notice = "扩展取消了会话切换。"
                applyUI(oldUI)
                restorePreview(previousMessages, runs: previousRuns, context: previousContext)
                return true
            }
        } catch {
            isTransitioning = false; sessionName = previousName
            applyUI(oldUI)
            restorePreview(previousMessages, runs: previousRuns, context: previousContext)
            self.error = error.localizedDescription
            return true
        }

        runtimes.removeValue(forKey: oldID)
        sidebar.runtimeBusy.removeValue(forKey: oldID); sidebar.runtimePendingUI.removeValue(forKey: oldID)
        old.id = session.id; old.file = session.path; old.name = session.title; old.project = session.cwd
        old.isBusy = false; old.idleSince = nil
        applyUI(targetUI, to: old)
        runtimes[session.id] = old; activeRuntime = old
        sidebar.runtimeBusy.removeValue(forKey: session.id); sidebar.runtimePendingUI.removeValue(forKey: session.id)
        sessionID = session.id; sessionFile = session.path; sessionName = session.title; project = session.cwd
        isConnected = true
        applyUI(targetUI)
        let persistedAlert = sidebar.consumePersistedAlert(for: session.id)
        if error == nil { error = persistedAlert }
        sidebar.runtimeAlerts.removeValue(forKey: session.id)
        contextKey = UUID().uuidString
        if let preview {
            runMetadata = preview.1
            transcript.reset(history: preview.0.map(\.message))
        } else {
            runMetadata = loadSavedRuns(for: session.id)
            transcript.reset()
        }
        taskStarted = nil; taskFinished = nil; taskUserIndex = nil
        btw.records = []; btw.messages = []
        queued = []; todos = .null; subagents = []; contextPercent = nil; stats = .null; commandOutputs = []
        isBusy = false; status = "就绪"
        completeRunsIfIdle()

        let token = contextKey, targetRPC = rpc
        Task { @MainActor [weak self] in
            guard let self else { return }
            do { try await self.refreshStateAndHistory() } catch {
                if token == self.contextKey { self.error = error.localizedDescription }
            }
            guard token == self.contextKey, self.rpc === targetRPC else { return }
            self.completeRunsIfIdle()
            self.isTransitioning = false
            self.status = self.isBusy ? "Omp 正在工作…" : "就绪"
            Task {
                if let catalog = try? await self.rpc.request("get_available_commands"), token == self.contextKey {
                    self.commands = catalog["commands"].array
                }
            }
            Task { await self.refreshSessions() }
        }
        return true
    }

    func restore(_ session: SavedSession) async {
        guard pendingSessionID == nil, !isTransitioning, session.id != sessionID else { return }
        pendingSessionID = session.id
        defer { pendingSessionID = nil }
        cacheCurrentTranscript()
        let previousMessages = transcript.messages, previousRuns = runMetadata
        let previousContext = contextKey
        let existing = runtimes[session.id].flatMap { $0.client.running ? $0 : nil }

        // Tier 1 (memory LRU) vs Tier 2 (bounded 1-3ms read-only JSONL tail preview).
        // Run the tail read in parallel with Omp's lease check so first-ever switches
        // paint in milliseconds without ever flashing a terminal-held session.
        let cachedEntry = transcriptCache.get(session.id)
        async let tailTask: SessionTailPreview? = (cachedEntry == nil)
            ? SessionIndex.readTailPreview(path: session.path)
            : nil

        if existing == nil, isConnected {
            do { try await ensureSessionNotHeld(session.id) }
            catch { self.error = error.localizedDescription; return }
        }

        let preview: ([TranscriptMessage], [String: JSON])?
        if let cachedEntry {
            preview = (cachedEntry.messages, cachedEntry.runs)
        } else if let tail = await tailTask {
            preview = (tail.messages, loadSavedRuns(for: session.id))
        } else {
            preview = nil
        }

        if existing == nil, canFastSwitch(session) {
            if await fastSwitchSession(session, preview: preview) { return }
        }

        isTransitioning = true
        let warm = existing == nil ? warmRuntime(for: session.cwd) : nil
        let previousName = sessionName
        let detachedOld = detachActiveForSwitch()
        var previewShown = false
        if let preview {
            reader.reset(preview.0, context: previousContext + "-preview-" + UUID().uuidString, runs: preview.1, busy: existing?.isBusy ?? false)
            previewShown = true
        }
        sessionName = session.title
        reader.beginSessionTransition(); defer { reader.endSessionTransition() }

        let runtime: SessionRuntime
        do {
            if let existing {
                runtime = existing
            } else if let warm {
                try await prepareWarmRuntime(warm, for: session)
                runtime = warm
            } else {
                runtime = try await beginRuntime(session: session, cwd: session.cwd)
            }
        } catch {
            isTransitioning = false; sessionName = previousName
            if let detachedOld, detachedOld.client.running { await reattachActive(detachedOld) }
            else if previewShown { restorePreview(previousMessages, runs: previousRuns, context: previousContext) }
            self.error = error.localizedDescription
            return
        }

        do {
            try await activate(runtime)
            if let detachedOld { retireDetachedIfIdle(detachedOld) }
            ensureWorkspaceWarps()
        } catch {
            isTransitioning = false; sessionName = previousName
            if let detachedOld, detachedOld.client.running, activeRuntime === runtime {
                suspendActiveUI(into: runtime)
                runtime.client.onEvent = nil; runtime.client.onExit = nil
                configureBackgroundCallbacks(runtime)
                if !runtime.id.isEmpty { runtimes[runtime.id] = runtime }
                sidebar.runtimeBusy[runtime.id] = runtime.isBusy
                await reattachActive(detachedOld)
            } else {
                restorePreview(previousMessages, runs: previousRuns, context: previousContext)
            }
            self.error = error.localizedDescription
        }
    }

    func newSession() async {
        guard pendingSessionID == nil, !isTransitioning else { return }
        pendingSessionID = "new-\(UUID().uuidString)"
        isTransitioning = true
        defer { pendingSessionID = nil }
        cacheCurrentTranscript()
        let previousMessages = transcript.messages, previousRuns = runMetadata, previousContext = contextKey
        let warm = warmRuntime(for: project)
        let detachedOld = detachActiveForSwitch()
        reader.reset([], context: previousContext + "-new-" + UUID().uuidString, runs: [:], busy: false)
        reader.beginSessionTransition(); defer { reader.endSessionTransition() }
        let runtime: SessionRuntime
        do {
            if let warm {
                prepareWarmRuntimeForNewSession(warm)
                runtime = warm
            } else {
                runtime = try await beginRuntime(session: nil, cwd: project)
            }
        } catch {
            isTransitioning = false
            if let detachedOld, detachedOld.client.running { await reattachActive(detachedOld) }
            else { restorePreview(previousMessages, runs: previousRuns, context: previousContext) }
            self.error = error.localizedDescription
            return
        }
        do {
            try await activate(runtime)
            if let detachedOld { retireDetachedIfIdle(detachedOld) }
            ensureWorkspaceWarps()
        } catch {
            isTransitioning = false
            if let detachedOld, detachedOld.client.running, activeRuntime === runtime {
                suspendActiveUI(into: runtime)
                runtime.client.onEvent = nil; runtime.client.onExit = nil
                configureBackgroundCallbacks(runtime)
                if !runtime.id.isEmpty { runtimes[runtime.id] = runtime }
                sidebar.runtimeBusy[runtime.id] = runtime.isBusy
                await reattachActive(detachedOld)
            } else {
                restorePreview(previousMessages, runs: previousRuns, context: previousContext)
            }
            self.error = error.localizedDescription
        }
    }

    @discardableResult
    private func detachActiveForSwitch() -> SessionRuntime? {
        guard let old = activeRuntime else { return nil }
        cacheCurrentTranscript()
        suspendActiveUI(into: old)
        old.client.onEvent = nil; old.client.onExit = nil
        configureBackgroundCallbacks(old)
        sidebar.runtimeBusy[old.id] = old.isBusy
        activeRuntime = nil
        return old
    }

    private func reattachActive(_ old: SessionRuntime) async {
        guard old.client.running else { return }
        isTransitioning = false
        old.client.onEvent = nil; old.client.onExit = nil
        activeRuntime = old; rpc = old.client
        configureActiveCallbacks(old.client)
        isConnected = true
        sidebar.runtimeBusy.removeValue(forKey: old.id)
        sessionID = old.id; sessionFile = old.file; sessionName = old.name; project = old.project
        approvalMode = old.approvalMode
        extensionStatuses.merge(old.extensionStatuses) { _, new in new }
        extensionWidgets.merge(old.extensionWidgets) { _, new in new }
        draft = old.draft; attachments = old.attachments
        notice = old.notice; noticeURL = old.noticeURL; error = old.lastError
        sidebar.runtimeAlerts.removeValue(forKey: old.id)
        old.notice = nil; old.noticeURL = nil; old.lastError = nil
        runMetadata = loadSavedRuns(for: old.id)
        reader.reset(transcript.messages, context: contextKey, runs: runMetadata, busy: old.isBusy)
        taskStarted = nil; taskFinished = nil; taskUserIndex = nil
        isBusy = old.isBusy
        try? await refreshStateAndHistory()
        resumeUI(for: old)
        status = isBusy ? "Omp 正在工作…" : "就绪"
    }

    private func ensureSessionNotHeld(_ id: String) async throws {
        let lease: JSON
        do {
            lease = try await rpc.request("get_session_lease", ["sessionIds": .array([.string(id)])], timeout: 10)
        } catch {
            throw OmpError("无法检查这个会话是否正被终端中的 Omp 使用，已拒绝切换：\(error.localizedDescription)")
        }
        let held = lease["held"].array.compactMap(\.string)
        let unknown = lease["unknown"].array.compactMap(\.string)
        if held.contains(id) {
            throw OmpError("这个会话正在被另一个 Omp 使用（例如终端中的当前会话）。请先在终端中结束或释放该会话，再从桌面端切换。")
        }
        if unknown.contains(id) {
            throw OmpError("Omp 无法确认这个会话的占用状态，已拒绝切换，避免与另一个进程同时写入。")
        }
        if !held.isEmpty || !unknown.isEmpty {
            throw OmpError("Omp 报告这个会话仍被占用，已拒绝切换。请先在终端中释放它。")
        }
    }

    // MARK: - Messaging & Session Management

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "/btw" { draft = ""; showRightPanel("btw"); return }
        if text.hasPrefix("/btw "), isConnected {
            let question = String(text.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            draft = ""; showRightPanel("btw")
            if !question.isEmpty { Task { await askBtw(question) } }
            return
        }
        guard isConnected, !isTransitioning, !isConnecting, pendingSessionID == nil, dialog == nil, !formPending, !text.isEmpty || !attachments.isEmpty else { return }
        var message = text
        let files = attachments.filter { $0.image == nil }.map { $0.url.path }
        if !files.isEmpty { message += "\n\n请读取以下文件：\n" + files.joined(separator: "\n") }
        let images = attachments.compactMap(\.image)
        let wasBusy = isBusy, client = rpc
        let savedDraft = draft, savedAttachments = attachments, ticketContext = contextKey
        draft = ""; attachments = []; error = nil
        let optimistic = wasBusy ? nil : transcript.addPending(message)
        if let optimistic {
            reader.update(transcript.messages, changed: [optimistic], tools: transcript.tools, changedTools: [], removed: [])
            reader.scrollToBottom()
        }
        if !wasBusy { isBusy = true; status = "正在发送…"; if !text.hasPrefix("/") { beginTask() } }
        Task {
            do {
                var payload: [String: JSON] = ["message": .string(message)]
                if !images.isEmpty { payload["images"] = .array(images) }
                if wasBusy {
                    _ = try await client.request("follow_up", payload)
                } else {
                    let response = try await client.request("prompt", payload, timeout: 60)
                    guard ticketContext == contextKey, client === rpc else { return }
                    if response["agentInvoked"] == .bool(false) {
                        if let optimistic { transcript.removePending(optimistic) }
                        finishTask(); await refreshHistory(); try await refreshState()
                    }
                }
            } catch {
                if client !== rpc, let backgroundRuntime = runtimes.values.first(where: { $0.client === client }) {
                    backgroundRuntime.isBusy = false
                    updateRuntimeBusy(backgroundRuntime.id, false)
                    finishRuns(for: backgroundRuntime.id)
                    if backgroundRuntime.draft.isEmpty { backgroundRuntime.draft = savedDraft; backgroundRuntime.attachments = savedAttachments }
                    backgroundRuntime.lastError = error.localizedDescription
                    sidebar.runtimeAlerts[backgroundRuntime.id] = true
                    sidebar.setPersistedAlert(error.localizedDescription, for: backgroundRuntime.id)
                }
                guard ticketContext == contextKey, client === rpc else { return }
                if let optimistic { transcript.removePending(optimistic); reader.reset(transcript.messages, context: contextKey) }
                if draft.isEmpty { draft = savedDraft; attachments = savedAttachments }
                finishTask(); self.error = error.localizedDescription
                try? await refreshState()
            }
        }
    }

    func stopGeneration() {
        guard isConnected else { return }
        status = "正在停止…"
        Task { do { _ = try await rpc.request("abort"); try await refreshState() } catch { self.error = error.localizedDescription } }
    }

    func deleteSession(_ session: SavedSession) async {
        guard !isConnecting, !isTransitioning, pendingSessionID == nil else { return }
        guard isConnected else { error = "连接本机 Omp 后才能删除会话。"; return }
        guard session.id != sessionID else { error = "这是当前打开的会话。请先新建或切换到其他会话，再删除。"; return }
        if let runtime = runtimes[session.id], runtime !== activeRuntime {
            guard !runtime.isBusy else {
                error = "这个会话仍在后台执行任务。请先切换到该会话停止任务，或等待任务结束后再删除。"
                return
            }
            runtime.intentionalStop = true
            guard await runtime.client.stop() else { error = "Omp 仍在保存这个后台会话，请稍后再删除。"; return }
            removeRuntime(runtime)
        }
        transcriptCache.remove(session.id)
        sidebar.runtimeAlerts.removeValue(forKey: session.id)
        sidebar.runtimeBusy.removeValue(forKey: session.id)
        sidebar.runtimePendingUI.removeValue(forKey: session.id)
        uiCache.removeValue(forKey: session.id); uiCacheOrder.removeAll { $0 == session.id }
        sidebar.clearPersistedAlert(for: session.id)
        UserDefaults.standard.removeObject(forKey: "desktop.runs." + session.id)
        do {
            try await ensureSessionNotHeld(session.id)
            let file = URL(fileURLWithPath: session.path)
            var targets = [file]
            let companions = file.deletingPathExtension()
            if FileManager.default.fileExists(atPath: companions.path) { targets.append(companions) }
            for target in targets { try FileManager.default.trashItem(at: target, resultingItemURL: nil) }
            await refreshSessions()
            notice = "已移到废纸篓：\(session.title)"
        } catch { self.error = error.localizedDescription }
    }

    func importSessionFile() {
        guard pendingSessionID == nil, !isConnecting, !isTransitioning else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.init(filenameExtension: "jsonl") ?? .json]
        panel.prompt = "恢复会话"; panel.message = "选择原版 Omp 的会话 JSONL 文件。"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let session = SessionIndex.read(url) else { return }
            Task { @MainActor in await self?.restore(session) }
        }
    }

    func loadEmptySessions() async {
        var roots = sessionRoots
        if !preferences.historyRoot.isEmpty { roots.append(URL(fileURLWithPath: (preferences.historyRoot as NSString).expandingTildeInPath)) }
        guard !roots.isEmpty else { emptySessions = []; return }
        let found = await SessionIndex.list(roots: roots, includeEmpty: true)
        let warmIDs = Set(runtimes.values.filter(\.warmWorkspace).map(\.id))
        emptySessions = found.filter { !$0.hasMessages && $0.id != sessionID && !warmIDs.contains($0.id) }
    }

    func trashEmptySessions() async {
        guard !cleaningEmptySessions else { return }
        cleaningEmptySessions = true; defer { cleaningEmptySessions = false }
        await loadEmptySessions()
        let warmIDs = Set(runtimes.values.filter(\.warmWorkspace).map(\.id))
        var candidates = emptySessions.filter { !warmIDs.contains($0.id) }
        if isConnected, !candidates.isEmpty {
            let ids = candidates.map { JSON.string($0.id) }
            if let lease = try? await rpc.request("get_session_lease", ["sessionIds": .array(ids)]) {
                let held = Set(lease["held"].array.compactMap(\.string))
                let unknown = Set(lease["unknown"].array.compactMap(\.string))
                candidates = candidates.filter { !held.contains($0.id) && !unknown.contains($0.id) }
            }
        }
        var removed = 0
        for session in candidates where session.id != sessionID {
            let file = URL(fileURLWithPath: session.path)
            var targets = [file]
            let companions = file.deletingPathExtension()
            if FileManager.default.fileExists(atPath: companions.path) { targets.append(companions) }
            do {
                for target in targets { try FileManager.default.trashItem(at: target, resultingItemURL: nil) }
                removed += 1
            } catch { self.error = error.localizedDescription }
        }
        await refreshSessions()
        await loadEmptySessions()
        notice = removed == 0 ? "没有可清理的空会话。" : "已清理 \(removed) 个空会话。"
    }

    func refreshSessions() async {
        guard !refreshingSessions else { return }
        refreshingSessions = true; defer { refreshingSessions = false }
        var roots = sessionRoots
        if !sessionFile.isEmpty {
            let directory = URL(fileURLWithPath: sessionFile).deletingLastPathComponent()
            roots.append(directory); roots.append(directory.deletingLastPathComponent())
        }
        if !preferences.historyRoot.isEmpty { roots.append(URL(fileURLWithPath: (preferences.historyRoot as NSString).expandingTildeInPath)) }
        guard !roots.isEmpty else { return }
        let found = await SessionIndex.list(roots: roots)
        let merged: [SavedSession]
        if !sessionsLoaded || sessions.isEmpty {
            merged = found
        } else {
            let byID = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
            let oldIDs = Set(sessions.map(\.id))
            merged = found.filter { !oldIDs.contains($0.id) } + sessions.compactMap { byID[$0.id] }
        }
        if merged != sessions { sessions = merged }
        if !sessionsLoaded { sessionsLoaded = true }
        ensureWorkspaceWarps()
    }

    // MARK: - Background Watchers & State Sync

    private func startBackgroundWatch() {
        guard backgroundWatch == nil else { return }
        backgroundWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                let background = self.runtimes.values.filter { $0 !== self.activeRuntime && $0.client.running && !$0.warmWorkspace }
                for runtime in background {
                    if Task.isCancelled { return }
                    guard let state = try? await runtime.client.request("get_state", timeout: 5) else { continue }
                    let busy = state["isStreaming"].bool || state["isCompacting"].bool || state["hasPendingAsyncWork"].bool
                    runtime.isBusy = busy
                    self.updateRuntimeBusy(runtime.id, busy)
                    if busy {
                        runtime.idleSince = nil
                    } else {
                        if runtime.idleSince == nil { runtime.idleSince = Date() }
                        let idle = Date().timeIntervalSince(runtime.idleSince ?? Date())
                        let pending = self.sidebar.runtimePendingUI[runtime.id] ?? 0
                        let staleNotice = runtime.notice != nil && idle > 600
                        let staleError = runtime.lastError != nil && idle > 1800
                        if pending == 0, runtime.draft.isEmpty, runtime.attachments.isEmpty,
                           (runtime.lastError == nil || staleError), (runtime.notice == nil || staleNotice), idle > 120 {
                            if let error = runtime.lastError { self.sidebar.setPersistedAlert(error, for: runtime.id) }
                            self.storeUI(self.uiState(from: runtime), id: runtime.id)
                            runtime.intentionalStop = true
                            _ = await runtime.client.stop()
                            self.removeRuntime(runtime)
                        }
                    }
                }
            }
        }
    }

    private func startSessionWatch() {
        guard sessionWatch == nil else { return }
        sessionWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, !Task.isCancelled else { return }
                guard NSApplication.shared.isActive else { continue }
                await self.refreshSessions()
            }
        }
    }

    func refreshState() async throws {
        let state = try await rpc.request("get_state")
        let oldID = sessionID
        let nextID = state["sessionId"].text
        sessionID = nextID
        if oldID != nextID {
            taskStarted = nil; taskFinished = nil; taskUserIndex = nil
            btw.records = []; btw.messages = []
            runMetadata = loadSavedRuns(for: nextID)
            reader.setRuns(runMetadata)
        }
        sessionFile = state["sessionFile"].text
        sessionName = state["sessionName"].string ?? "新会话"
        let nextModelID = state["model"]["id"].text
        let nextProvider = state["model"]["provider"].text
        let nextModelName = state["model"]["name"].string ?? (nextModelID.isEmpty ? "未选择模型" : nextModelID)
        if modelID != nextModelID { modelID = nextModelID }
        if modelProvider != nextProvider { modelProvider = nextProvider }
        if modelName != nextModelName { modelName = nextModelName }
        publishModelNames()
        let nextThinking = state["configuredThinkingLevel"].string ?? state["thinkingLevel"].string ?? "off"
        if thinking != nextThinking { thinking = nextThinking }
        let discoveredLevels = state["thinkingLevels"].array.compactMap(\.string)
        if !discoveredLevels.isEmpty {
            if thinkingLevels != discoveredLevels { thinkingLevels = discoveredLevels }
        } else if thinkingLevels.isEmpty {
            if let levels = try? await rpc.request("get_available_thinking_levels") {
                thinkingLevels = levels["levels"].array.compactMap(\.string)
            }
        }
        let nextBusy = state["isStreaming"].bool || state["isCompacting"].bool || state["hasPendingAsyncWork"].bool
        if isBusy != nextBusy { isBusy = nextBusy }
        if isBusy, taskStarted == nil {
            let unfinished = runMetadata.compactMap { key, value -> (Int, Double)? in
                let run = value.object ?? [:]
                guard run["finished"]?.bool == false, let sent = run["sent"]?.number, let index = Int(key) else { return nil }
                return (index, sent)
            }.max { $0.1 < $1.1 }
            if let (index, sent) = unfinished {
                taskStarted = Date(timeIntervalSince1970: sent / 1000); taskFinished = nil; taskUserIndex = index
            }
        }
        let nextPercent = state["contextUsage"]["percent"].number
        if contextPercent != nextPercent { contextPercent = nextPercent }
        if todos != state["todoPhases"] { todos = state["todoPhases"] }
        let nextQueued = (state["queuedMessages"]["steering"].array + state["queuedMessages"]["followUp"].array).compactMap(\.string)
        if queued != nextQueued { queued = nextQueued }
        if !isBusy {
            finishTask(); completeRunsIfIdle()
            taskStarted = nil; taskFinished = nil; taskUserIndex = nil
            status = "就绪"
        }
        if let activeRuntime {
            if activeRuntime.id != sessionID, !sessionID.isEmpty {
                if !activeRuntime.id.isEmpty { runtimes.removeValue(forKey: activeRuntime.id) }
                activeRuntime.id = sessionID
            }
            activeRuntime.file = sessionFile; activeRuntime.name = sessionName; activeRuntime.isBusy = isBusy
            if !sessionID.isEmpty { runtimes[sessionID] = activeRuntime }
            sidebar.runtimeBusy.removeValue(forKey: sessionID)
        }
    }

    private func publishModelNames() {
        var map: [String: String] = ["__current": modelName]
        for item in availableModels {
            let id = item["id"].text
            guard !id.isEmpty else { continue }
            let name = item["name"].string ?? id
            let provider = item["provider"].text
            map[id] = name; map[id.lowercased()] = name
            if !provider.isEmpty { map["\(provider)/\(id)"] = name }
        }
        if !modelID.isEmpty { map[modelID] = modelName; map[modelID.lowercased()] = modelName }
        reader.setModelNames(map)
    }

    private func refreshStateAndHistory() async throws {
        async let state: Void = refreshState()
        async let history: Void = refreshHistory()
        try await state
        await history
        cacheCurrentTranscript()
    }

    private func cacheCurrentTranscript() {
        transcriptCache.set(sessionID, messages: transcript.messages, runs: runMetadata)
    }

    private func restorePreview(_ messages: [TranscriptMessage], runs: [String: JSON], context: String) {
        reader.reset(messages, context: context, runs: runs, busy: isBusy)
    }

    private func refreshHistory() async {
        if availableModels.isEmpty { await loadModels() }
        do {
            var messages: [JSON] = [], cursor: String?
            repeat {
                var fields: [String: JSON] = ["limit": .number(100)]
                if let cursor { fields["cursor"] = .string(cursor) }
                let result = try await rpc.request("get_messages_page", fields)
                messages += result["messages"].array; cursor = result["nextCursor"].string
            } while cursor != nil
            transcript.reset(history: messages + commandOutputs)
            reader.reconcileHistory(transcript.messages, context: contextKey)
        } catch { self.error = "读取会话失败：\(error.localizedDescription)" }
    }

    func loadModels() async {
        guard isConnected else { return }
        do {
            let result = try await rpc.request("get_available_models", timeout: 60)
            availableModels = result["models"].array
            modelsLoadedAt = Date()
            publishModelNames()
            let levels = try await rpc.request("get_available_thinking_levels")
            let discovered = levels["levels"].array.compactMap(\.string)
            if !discovered.isEmpty { thinkingLevels = discovered }
        } catch { self.error = error.localizedDescription }
    }

    func selectModel(_ model: JSON) async {
        guard canChangeSession else { return }
        do {
            _ = try await rpc.request("set_model", ["provider": model["provider"], "modelId": model["id"]])
            try await refreshState(); showingModels = false
        } catch { self.error = error.localizedDescription }
    }

    func setThinking(_ value: String) {
        guard canChangeSession else { return }
        Task { do { _ = try await rpc.request("set_thinking_level", ["level": .string(value)]); try await refreshState() } catch { self.error = error.localizedDescription } }
    }

    func refreshInspector() async {
        guard isConnected else { return }
        do {
            async let nextStats = rpc.request("get_session_stats")
            async let nextSubs = rpc.request("get_subagents")
            stats = try await nextStats
            subagents = try await nextSubs["subagents"].array
        } catch { self.error = error.localizedDescription }
    }

    // MARK: - Attachments & Extension UI

    func attachFiles(_ urls: [URL]) async {
        do {
            for url in urls.prefix(12) {
                guard !attachments.contains(where: { $0.url == url }) else { continue }
                let imageTypes: [String: String] = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp", "gif": "image/gif"]
                if let mime = imageTypes[url.pathExtension.lowercased()] {
                    let data = try await Task.detached { try Data(contentsOf: url) }.value
                    let already = attachments.compactMap(\.image).reduce(0) { $0 + $1["data"].text.utf8.count }
                    guard data.count * 4 / 3 + already < 850_000 else {
                        throw OmpError("图片过大，请压缩后重试（所有图片合计约 600 KB 以内），或作为文件路径让 Omp 读取。")
                    }
                    attachments.append(.init(url: url, image: .object(["type": .string("image"), "mimeType": .string(mime), "data": .string(data.base64EncodedString())])))
                } else {
                    attachments.append(.init(url: url, image: nil))
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func chooseAttachments() {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        panel.begin { [weak self] response in
            if response == .OK { Task { @MainActor in await self?.attachFiles(panel.urls) } }
        }
    }

    func respond(_ response: JSON) {
        let id = response["id"].text
        guard let request = requests.removeValue(forKey: id) else { return }
        dialogTimeouts.removeValue(forKey: id)?.cancel()
        var payload = response.object ?? [:]; payload["type"] = .string("extension_ui_response")
        payload = payload.filter { ["type", "id", "value", "confirmed", "cancelled", "timedOut", "data", "answers"].contains($0.key) }
        do { try rpc.send(.object(payload)) } catch { self.error = error.localizedDescription }
        if request["method"].text == "form" { formPending = false; reader.showForm(.null) }
        if dialog?.id == id { dialog = nil }
        dialogQueue.removeAll { $0.id == id }; showNextDialog()
    }

    private func receive(_ event: JSON) {
        let changed = transcript.consume(event)
        let changedTools = transcript.changedTools
        if event["type"].text == "message_end", event["message"]["role"].text == "user", taskStarted != nil { publishRun() }
        if !changed.isEmpty || !changedTools.isEmpty || !transcript.removedIDs.isEmpty {
            reader.update(transcript.messages, changed: changed, tools: transcript.tools, changedTools: changedTools, removed: transcript.removedIDs)
        }
        switch event["type"].text {
        case "agent_start": if !isBusy { isBusy = true }; status = "Omp 正在工作…"; beginTask()
        case "session_settled": finishTask(); if isBusy { isBusy = false }; completeRunsIfIdle(); status = "就绪"; scheduleRefresh()
        case "agent_end": scheduleRefresh()
        case "prompt_result":
            if event["status"].text == "error" { error = event["error"]["message"].string ?? event["error"].string ?? "Omp 执行失败（未返回错误说明）" }
            if event["sessionSettled"].bool { finishTask(); if isBusy { isBusy = false }; completeRunsIfIdle(); status = "就绪" }
            scheduleRefresh()
        case "btw_record": applyBtwRecord(event["record"])
        case "btw_delta": applyBtwDelta(event["recordId"].text, event["delta"].text)
        case "model_changed", "thinking_level_changed", "goal_updated", "config_update", "session_info_update": scheduleRefresh()
        case "command_output":
            let message: JSON = .object(["role": .string("system"), "content": .string(Self.stripANSI(event["text"].text))])
            commandOutputs.append(message)
            let id = "command-" + UUID().uuidString
            let changed = transcript.consume(.object(["type": .string("message_end"), "messageId": .string(id), "message": message]))
            reader.update(transcript.messages, changed: changed, tools: transcript.tools, changedTools: [], removed: transcript.removedIDs)
        case "subagent_progress", "subagent_lifecycle":
            if showingInspector { scheduleRefresh() }
        case "queue_update":
            let next = (event["steering"].array + event["followUp"].array).compactMap(\.string)
            if queued != next { queued = next }
        case "available_commands_update":
            let next = event["commands"].array
            if commands != next { commands = next }
        case "notice":
            if event["level"].text == "error" { error = event["message"].text }
            else { notice = event["message"].text }
        case "extension_error": error = "扩展错误：\(event["error"].text)"
        case "extension_ui_request": receiveUI(event)
        case "auto_compaction_start", "manual_compaction_start": status = "正在压缩上下文…"
        case "auto_retry_start": status = "Omp 正在重试…"
        case "rpc_frame_error": error = "Omp 返回的内容超过协议限制。"
        default: break
        }
    }

    private func receiveUI(_ request: JSON) {
        let method = request["method"].text, id = request["id"].text
        switch method {
        case "notify": notice = request["message"].text
        case "setStatus":
            let key = request["statusKey"].text
            if let text = request["statusText"].string {
                let value = Self.stripANSI(text)
                if extensionStatuses[key] != value { extensionStatuses[key] = value }
            } else { extensionStatuses.removeValue(forKey: key) }
        case "setWidget":
            let key = request["widgetKey"].text
            if request["widgetLines"] == .null { extensionWidgets.removeValue(forKey: key) }
            else {
                let value = request["widgetLines"].array.compactMap(\.string).map(Self.stripANSI)
                if extensionWidgets[key] != value { extensionWidgets[key] = value }
            }
        case "setTitle": sessionName = request["title"].text
        case "set_editor_text": draft = request["text"].text
        case "open_url":
            let text = request["launchUrl"].string ?? request["url"].text
            noticeURL = URL(string: text); notice = request["instructions"].string ?? "Omp 请求在浏览器中继续登录。"
        case "cancel":
            let target = request["targetId"].text
            requests.removeValue(forKey: target); dialogTimeouts.removeValue(forKey: target)?.cancel()
            dialogQueue.removeAll { $0.id == target }
            if dialog?.id == target { dialog = nil }
            if formPending { formPending = false; reader.showForm(.null) }
            showNextDialog()
        case "confirm", "select", "input", "editor", "ask", "form":
            guard !id.isEmpty else { return }
            requests[id] = request
            dialogQueue.append(.init(id: id, request: request)); showNextDialog()
            if let timeout = request["timeout"].number, timeout > 0 {
                dialogTimeouts[id] = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(min(timeout, 86_400_000))) } catch { return }
                    self?.respond(.object(["id": .string(id), "cancelled": .bool(true), "timedOut": .bool(true)]))
                }
            }
        default:
            if !id.isEmpty { try? rpc.send(.object(["type": .string("extension_ui_response"), "id": .string(id), "cancelled": .bool(true)])) }
            notice = "此扩展交互暂不支持：\(method)。可在 CLI 中使用。"
        }
    }

    private func showNextDialog() {
        guard dialog == nil, !formPending, !dialogQueue.isEmpty else { return }
        let next = dialogQueue.removeFirst()
        if next.request["method"].text == "form" { formPending = true; reader.showForm(next.request) }
        else { dialog = next }
    }

    private func clearDialogs() {
        dialogTimeouts.values.forEach { $0.cancel() }; dialogTimeouts = [:]; requests = [:]
        dialogQueue = []; dialog = nil; formPending = false; reader.showForm(.null)
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        let token = contextKey
        refreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard let self, token == self.contextKey, self.isConnected, !self.isTransitioning, !self.isConnecting else { return }
            try? await self.refreshState(); await self.refreshSessions()
            if self.showingInspector { await self.refreshInspector() }
        }
    }

    private func resetTranscript(preservingReader: Bool = false) {
        contextKey = UUID().uuidString; transcript.reset(); sessionID = ""; sessionFile = ""; sessionName = "新会话"
        taskStarted = nil; taskFinished = nil; taskUserIndex = nil; runMetadata = [:]; btw.records = []; btw.messages = []
        queued = []; todos = .null; subagents = []; contextPercent = nil; stats = .null; commandOutputs = []
        if !preservingReader { reader.reset([], context: contextKey, runs: [:], busy: false) }
    }

    // MARK: - Preferences, Actions & Shutdown

    func savePreferences(_ value: DesktopPreferences) { preferences = value; value.save(); applyAppearance() }

    func applyAppearance() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            context.allowsImplicitAnimation = true
            NSApp.appearance = preferences.appearance == "system" ? nil : NSAppearance(named: preferences.appearance == "dark" ? .darkAqua : .aqua)
        }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        reader.setAppearance(dark: dark, fontSize: preferences.fontSize, width: preferences.limitReaderWidth ? preferences.readerWidth : 0, padding: preferences.readerPadding, showThinking: !hideThinking, toolActivity: toolActivity, hideProgress: preferences.hideProgressMessages)
        aside.setAppearance(dark: dark, fontSize: preferences.fontSize)
        aside2.setAppearance(dark: dark, fontSize: preferences.fontSize)
    }

    func renameSession(_ session: SavedSession, name: String) async {
        guard canChangeSession, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await restore(session); guard sessionID == session.id else { return }
        do { _ = try await rpc.request("set_session_name", ["name": .string(name)]); try await refreshState(); await refreshSessions() }
        catch { self.error = error.localizedDescription }
    }

    func forkSession(_ session: SavedSession) async {
        guard canChangeSession else { return }; await restore(session); guard sessionID == session.id else { return }
        isTransitioning = true; defer { isTransitioning = false }
        do {
            let result = try await rpc.request("fork")
            guard !result["cancelled"].bool else { return }
            resetTranscript(); try await refreshStateAndHistory(); await refreshSessions()
        } catch { self.error = error.localizedDescription }
    }

    func setApprovalMode(_ mode: String) async {
        guard canChangeSession, isConnected, ["", "always-ask", "always-ask-cached", "write", "yolo"].contains(mode), mode != approvalMode, let env = environment else { return }
        let previous = approvalMode, file = sessionFile
        isTransitioning = true; defer { isTransitioning = false; expectedExit = false }
        do {
            expectedExit = true
            guard await rpc.stop() else { throw OmpError("Omp 仍在保存，请稍后再更改权限。") }
            expectedExit = false
            var args = mode.isEmpty ? [] : ["--approval-mode", mode]
            if !file.isEmpty, FileManager.default.fileExists(atPath: file) { args += ["--resume", file] }
            try await rpc.start(executable: env.executable, cwd: project, environment: env.variables, arguments: args)
            approvalMode = mode; if let activeRuntime { activeRuntime.approvalMode = mode }; isConnected = true
            try await refreshStateAndHistory()
            _ = try await rpc.request("set_subagent_subscription", ["level": .string("progress")])
            commands = try await rpc.request("get_available_commands")["commands"].array
            retireWarmRuntimes()
        } catch {
            if !rpc.running { approvalMode = previous }
            self.error = error.localizedDescription; isConnected = rpc.running
        }
    }

    func exportMarkdown() {
        let text = transcript.messages.map { item in
            let role = item.message["role"].text
            return "## \(role == "user" ? "You" : role == "assistant" ? "Omp" : role)\n\n\(TranscriptStore.plainText(item.message))"
        }.joined(separator: "\n\n---\n\n")
        let panel = NSSavePanel(); panel.nameFieldStringValue = "Omp 会话.md"; panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { self?.error = error.localizedDescription }
        }
    }

    func releaseToCLI() async {
        guard !sessionID.isEmpty, let environment else { return }
        expectedExit = true
        guard await rpc.stop() else { error = "Omp 仍在关闭，请稍候再试。"; return }
        isConnected = false; isBusy = false
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let profile = preferences.profile.isEmpty ? "" : " --profile " + quote(preferences.profile)
        let command = "cd " + quote(project) + " && " + quote(environment.executable) + profile + " --resume " + quote(sessionID)
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command, forType: .string)
        notice = "会话已释放，续接命令已复制。粘贴到终端即可继续。"; status = "会话已交给 CLI"
    }

    func shutdown() async -> Bool {
        expectedExit = true; clearDialogs()
        backgroundWatch?.cancel(); backgroundWatch = nil
        sessionWatch?.cancel(); sessionWatch = nil
        configWatcher?.cancel(); configWatcher = nil
        var seen = Set<ObjectIdentifier>(), clients: [RPCClient] = []
        for client in [rpc] + runtimes.values.map(\.client) + retiringClients {
            if seen.insert(ObjectIdentifier(client)).inserted { clients.append(client) }
        }
        var okay = true
        await withTaskGroup(of: Bool.self) { group in
            for client in clients { group.addTask { await client.stop() } }
            for await result in group { okay = result && okay }
        }
        isConnected = false
        return okay
    }

    // MARK: - Helpers & Preview Checks

    private static let ansiPattern = try! NSRegularExpression(pattern: "\u{001B}\\[[0-?]*[ -/]*[@-~]")
    private static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{001B}") else { return text }
        return ansiPattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    private func checkPresentationEvents() {
        receiveUI(.object(["method": .string("setStatus"), "statusKey": .string("deepseek-balance"), "statusText": .string("\u{001B}[31m余额 ¥12.34 · 本轮 ¥0.001\u{001B}[0m")]))
        precondition(extensionStatuses["deepseek-balance"] == "余额 ¥12.34 · 本轮 ¥0.001")
        receiveUI(.object(["method": .string("setStatus"), "statusKey": .string("deepseek-balance")]))
        precondition(extensionStatuses.isEmpty)
        receiveUI(.object(["method": .string("setWidget"), "widgetKey": .string("fixture"), "widgetLines": .array([.string("一行")])]))
        precondition(extensionWidgets["fixture"] == ["一行"])
        receiveUI(.object(["method": .string("setWidget"), "widgetKey": .string("fixture")]))
        precondition(extensionWidgets.isEmpty)
        beginTask(); let started = taskStarted; finishTask(); let finished = taskFinished; finishTask()
        precondition(started != nil && finished != nil && taskFinished == finished)
        taskStarted = nil; taskFinished = nil; taskUserIndex = nil; runMetadata = [:]; reader.setRuns([:])
        print("PASS: official extension status/widget fields, status removal, ANSI stripping, desktop task timing stops once.")
    }

    private func loadPreview() {
        project = "/Users/callum/code/Omp"; sessionName = "阅读体验 · 原生与公式"; modelName = "本地预览"; status = "预览 · 不调用模型"
        transcript.reset(history: [
            .object(["role": .string("user"), "content": .string("解释注意力机制，并给出公式和一个 Swift 示例。")]),
            .object(["role": .string("assistant"), "content": .array([
                .object(["type": .string("thinking"), "thinking": .string("从查询、键和值的含义开始，再解释缩放与 softmax。")]),
                .object(["type": .string("text"), "text": .string("## 让每个词找到它需要的信息\n\n注意力机制根据相关性，对信息进行**加权汇总**。查询 $Q$ 与键 $K$ 计算相似度，再对值 $V$ 加权：\n\n$$\\operatorname{Attention}(Q,K,V)=\\operatorname{softmax}\\!\\left(\\frac{QK^{\\mathsf T}}{\\sqrt{d_k}}\\right)V$$\n\n| 符号 | 含义 |\n| --- | --- |\n| $Q$ | 当前想寻找的信息 |\n| $K$ | 每条信息的索引 |\n| $V$ | 实际用于汇总的内容 |\n\n### 一个小例子\n\n```swift\nlet scores = [1.2, 0.3, 2.1]\nlet weights = softmax(scores)\nlet output = zip(weights, values).map(*).reduce(0, +)\n```\n\n> 阅读历史时，新的输出会继续生成，阅读位置保持稳定。\n\n矩阵、积分与分段函数也可以清晰排版：\n\n$$A=\\begin{pmatrix}a&b\\\\c&d\\end{pmatrix},\\qquad \\int_{-\\infty}^{\\infty}e^{-x^2}\\,dx=\\sqrt{\\pi}$$\n\n$$f(x)=\\begin{cases}x^2,&x\\ge0\\\\-x,&x<0\\end{cases}$$\n\n支持中文、αβγ、∇、ℝ 和公式中的 $\\mathbb{E}[X]$。")])
            ])])
        ])
        if ProcessInfo.processInfo.arguments.contains("--ui-audit") {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("omp-ui-audit-session.jsonl")
            let header: JSON = .object(["type": .string("session"), "id": .string("ui-audit-session"), "cwd": .string(project), "title": .string("界面检查会话")])
            if let data = try? header.encoded() { try? data.write(to: file); sessions = SessionIndex.read(file).map { [$0] } ?? [] }
        }
        reader.reset(transcript.messages, context: "preview")
    }
}

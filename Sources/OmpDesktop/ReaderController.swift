import AppKit
import Combine
import CefKit
import OmpCore

@MainActor
final class ReaderController: ObservableObject, CefPageDelegate {
    let page: CefPage
    let bridge = CefBridge(name: "ompHost")
    @Published private(set) var showsWelcome = true
    @Published var isReady = false
    @Published var loadError: String?
    var onResponse: ((JSON) -> Void)?
    var onCopy: ((String) -> Void)?
    var checkNativeLayout: (() async throws -> Void)?

    private var pending: [String: TranscriptMessage] = [:]
    private var pendingOrder: [String] = []
    private var pendingRemoved: Set<String> = []
    private var tools: [String: JSON] = [:]
    private var pendingTools: [String: JSON] = [:]
    private var flushTask: Task<Void, Never>?
    private var snapshot: [TranscriptMessage] = []
    private var contextID = "welcome"
    private var viewport: [String: Double] = [:]
    weak var canvas: ReaderCanvasView?
    private var runs: [String: JSON] = [:]
    private var modelNames: [String: String] = [:]
    private var busy = false
    private var form: JSON = .null
    private var holdingSession = false
    private var deferredSession: ([TranscriptMessage], String)?
    private var rendererCheckStarted = false
    private var appearance: [String: JSON] = ["dark": .bool(false), "fontSize": .number(16), "width": .number(920), "padding": .number(32)]

    init() {
        bridge.access = .mainFrame
        var config = CefPage.Configuration()
        config.backgroundColor = .ompContentBackground
        config.contextMenu.isEnabled = false
        config.bridges = [bridge]
        page = CefPage(url: URL(string: "omp://reader/index.html?v=9")!, configuration: config)
        page.delegate = self
        bridge.handle("respond") { [weak self] (value: JSON, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader", (try? value.encoded().count) ?? Int.max < 1_048_576 else { return false }
            self.onResponse?(value); return true
        }
        bridge.handle("copy") { [weak self] (value: String, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader", value.utf8.count < 16_777_216 else { return false }
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
            self.onCopy?(value); return true
        }
        bridge.handle("ready") { [weak self] (_: Bool, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader" else { return false }
            self.isReady = true; self.loadError = nil; self.publishSnapshot(); return true
        }
    }

    func beginSessionTransition() { holdingSession = true; deferredSession = nil }

    func endSessionTransition() {
        holdingSession = false
        if let value = deferredSession {
            deferredSession = nil
            reconcileHistory(value.0, context: value.1)
        }
    }

    private func visiblyEqual(_ lhs: [TranscriptMessage], _ rhs: [TranscriptMessage]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            if a.streaming != b.streaming { return false }
            for key in ["role", "content", "model", "errorMessage", "isError"] {
                if a.message[key] != b.message[key] { return false }
            }
        }
        return true
    }

    /// Reconcile authoritative Omp history against what is already painted on screen
    /// (from LRU cache or bounded JSONL tail preview).
    /// - Exact match: zero bridge calls, zero DOM work.
    /// - Tail-suffix match (e.g. preview had last 40 messages, Omp returned all 200):
    ///   silently prepend older off-screen messages & remap IDs with zero visible DOM mutation.
    /// - Otherwise: atomic single-frame reset.
    func reconcileHistory(_ messages: [TranscriptMessage], context: String) {
        if holdingSession { deferredSession = (messages, context); return }
        if visiblyEqual(messages, snapshot) {
            if isReady, zip(snapshot, messages).contains(where: { $0.0.id != $0.1.id }) {
                var idMap: [String: String] = [:]
                idMap.reserveCapacity(messages.count)
                for (old, new) in zip(snapshot, messages) where old.id != new.id {
                    idMap[old.id] = new.id
                }
                bridge.emit("prependHistory", PrependPayload(older: [], idMap: idMap, context: context, runs: runs), to: page)
            }
            snapshot = messages; contextID = context
            pending = [:]; pendingOrder = []; pendingRemoved = []
            return
        }
        if !snapshot.isEmpty, messages.count > snapshot.count {
            let tailCount = snapshot.count
            let tail = Array(messages.suffix(tailCount))
            if visiblyEqual(tail, snapshot) {
                let older = Array(messages.prefix(messages.count - tailCount))
                var idMap: [String: String] = [:]
                idMap.reserveCapacity(tailCount)
                for (old, new) in zip(snapshot, tail) where old.id != new.id {
                    idMap[old.id] = new.id
                }
                snapshot = messages; contextID = context
                pending = [:]; pendingOrder = []; pendingRemoved = []
                if isReady {
                    bridge.emit("prependHistory", PrependPayload(older: older, idMap: idMap, context: context, runs: runs), to: page)
                }
                return
            }
        }
        reset(messages, context: context)
    }

    /// Backwards-compatible alias used by callers/checks.
    func resetIfVisiblyChanged(_ messages: [TranscriptMessage], context: String) {
        reconcileHistory(messages, context: context)
    }

    private func setWelcome(_ value: Bool) {
        if showsWelcome != value { showsWelcome = value }
    }

    func reset(_ messages: [TranscriptMessage], context: String, runs: [String: JSON]? = nil, busy: Bool? = nil) {
        if holdingSession { deferredSession = (messages, context); return }
        if let runs { self.runs = runs }
        if let busy { self.busy = busy }
        setWelcome(messages.isEmpty && form == .null)
        snapshot = messages; contextID = context
        flushTask?.cancel(); flushTask = nil
        pending = [:]; pendingOrder = []; pendingRemoved = []; pendingTools = [:]; tools = [:]
        if isReady {
            bridge.emit("reset", Snapshot(messages: snapshot, tools: tools, context: contextID, runs: self.runs, busy: self.busy, models: modelNames), to: page)
        }
    }

    func update(_ messages: [TranscriptMessage], changed: [String], tools: [String: JSON], changedTools: [String], removed: [String] = []) {
        guard !holdingSession else { return }
        if !removed.isEmpty { pendingRemoved.formUnion(removed) }
        setWelcome(messages.isEmpty && form == .null)
        snapshot = messages; self.tools = tools
        for id in changed {
            if let message = messages.last(where: { $0.id == id }) {
                if pending[id] == nil { pendingOrder.append(id) }
                pending[id] = message
            }
        }
        for id in changedTools { if let tool = tools[id] { pendingTools[id] = tool } }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            guard let self else { return }; self.flushTask = nil
            guard self.isReady else { return }
            guard !self.pending.isEmpty || !self.pendingTools.isEmpty || !self.pendingRemoved.isEmpty else { return }
            let removed = self.pendingRemoved
            let messages = self.pendingOrder.compactMap { removed.contains($0) ? nil : self.pending[$0] }
            self.bridge.emit("patch", Patch(messages: messages, tools: self.pendingTools, removed: Array(removed)), to: self.page)
            self.pending = [:]; self.pendingOrder = []; self.pendingTools = [:]; self.pendingRemoved = []
        }
    }

    func showForm(_ value: JSON) {
        form = value
        setWelcome(snapshot.isEmpty && value == .null)
        if isReady { bridge.emit("form", value, to: page) }
    }

    func setAppearance(dark: Bool, fontSize: Double, width: Double = 2400, padding: Double = 8, showThinking: Bool = true, toolActivity: String = "detailed", hideProgress: Bool = true, sidebarWidth: Double = 0) {
        let next: [String: JSON] = ["dark": .bool(dark), "fontSize": .number(fontSize), "width": .number(width), "padding": .number(padding), "showThinking": .bool(showThinking), "toolActivity": .string(toolActivity), "hideProgress": .bool(hideProgress), "sidebarWidth": .number(sidebarWidth)]
        guard appearance != next else { return }
        appearance = next
        if isReady { bridge.emit("appearance", appearance, to: page) }
    }

    func setViewport(width: Double, height: Double) {
        let next: [String: Double] = ["width": width, "height": height]
        guard viewport != next else { return }
        viewport = next
        if isReady { bridge.emit("viewport", viewport, to: page) }
    }

    func anticipateViewportWidth(_ width: Double) {
        guard let height = viewport["height"], width > 0, abs((viewport["width"] ?? 0) - width) > 0.5 else { return }
        viewport = ["width": width, "height": height]
        if isReady {
            var payload = viewport
            payload["animate"] = 1
            bridge.emit("viewport", payload, to: page)
        }
    }

    func setRuns(_ value: [String: JSON]) {
        guard runs != value else { return }
        runs = value
        if isReady, !holdingSession { bridge.emit("runs", runs, to: page) }
    }

    func setBusy(_ value: Bool) {
        guard busy != value else { return }
        busy = value
        if isReady, !holdingSession { bridge.emit("busy", value, to: page) }
    }

    func setModelNames(_ value: [String: String]) {
        guard modelNames != value else { return }
        modelNames = value
        if isReady, !holdingSession { bridge.emit("models", value, to: page) }
    }

    func scrollToBottom() { if isReady { page.executeJavaScript("window.reader?.bottom()") } }
    func find(_ text: String) { if text.isEmpty { page.stopFinding(clearingSelection: true) } else { page.find(text) } }
    func reload() { isReady = false; loadError = nil; page.reload() }

    private func publishSnapshot() {
        flushTask?.cancel(); flushTask = nil
        pending = [:]; pendingOrder = []; pendingRemoved = []; pendingTools = [:]
        bridge.emit("appearance", appearance, to: page)
        if !viewport.isEmpty { bridge.emit("viewport", viewport, to: page) }
        bridge.emit("reset", Snapshot(messages: snapshot, tools: tools, context: contextID, runs: runs, busy: busy, models: modelNames), to: page)
        if form != .null { bridge.emit("form", form, to: page) }
        if ProcessInfo.processInfo.arguments.contains("--renderer-check"), !rendererCheckStarted {
            rendererCheckStarted = true
            Task { await runRendererCheck() }
        }
    }

    private func runRendererCheck() async {
        do {
            var ready = false
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(200))
                ready = (try? await page.evaluateJavaScript("window.reader?.diagnostics().math >= 7", as: Bool.self)) ?? false
                if ready { break }
            }
            guard ready else {
                if let image = try? await page.snapshot() { try? image.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("omp-reader-failure.png")) }
                throw OmpError("Formula render did not finish: \((try? await page.evaluateJavaScript("JSON.stringify(window.reader?.diagnostics())", as: String.self)) ?? "no diagnostics")")
            }
            let valid = try await page.evaluateJavaScript("document.querySelectorAll('table').length === 1 && document.querySelectorAll('.code-head button').length === 1 && window.reader.diagnostics().mathErrors === 0", as: Bool.self)
            guard valid else { throw OmpError("Markdown, code or math check failed") }
            page.executeJavaScript("document.querySelector('#viewport').scrollTop=0")
            try await Task.sleep(for: .milliseconds(400))
            let screenshot = try await page.snapshot()
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("omp-reader-check.png")
            try screenshot.write(to: output)
            let request: JSON = .object(["id": .string("fixture-form"), "method": .string("form"), "html": .string("<form><fieldset><legend>选择</legend><label><input type='radio' name='answer' value='yes' required>是</label><label><input type='radio' name='answer' value='no'>否</label></fieldset><textarea name='notes'></textarea><script>window.top.__injected=true</script></form>")])
            let previous = onResponse; var received: JSON = .null
            onResponse = { received = $0 }
            showForm(request)
            try await Task.sleep(for: .milliseconds(400))
            _ = try await page.evaluateJavaScript("(() => { const d=document.querySelector('#form-frame').contentDocument; d.querySelector('input[value=yes]').checked=true; d.querySelector('textarea').value='中文与符号 ∇'; document.querySelector('#form-submit').click(); return true; })()", as: Bool.self)
            for _ in 0..<30 { if received != .null { break }; try await Task.sleep(for: .milliseconds(50)) }
            onResponse = previous
            guard received["data"]["answer"].text == "yes", received["data"]["notes"].text == "中文与符号 ∇" else { throw OmpError("HTML form response check failed") }
            let safe = try await page.evaluateJavaScript("window.__injected !== true && document.querySelector('#form-frame').contentDocument.querySelectorAll('script').length === 0", as: Bool.self)
            guard safe else { throw OmpError("Form isolation check failed") }
            showForm(.null)
            let baseline = snapshot
            let pending = TranscriptMessage(id: "pending-check", message: .object(["role": .string("user"), "content": .string("fixture")]), streaming: false)
            update(baseline + [pending], changed: [pending.id], tools: tools, changedTools: [])
            try await Task.sleep(for: .milliseconds(120))
            let canonical = TranscriptMessage(id: "canonical-check", message: pending.message, streaming: false)
            update(baseline + [canonical], changed: [canonical.id], tools: tools, changedTools: [], removed: [pending.id])
            try await Task.sleep(for: .milliseconds(120))
            let reconciled = try await page.evaluateJavaScript("document.querySelectorAll('[data-id=\"pending-check\"]').length===0 && document.querySelectorAll('[data-id=\"canonical-check\"]').length===1", as: Bool.self)
            guard reconciled else { throw OmpError("Optimistic message reconciliation failed") }
            try await DesktopChecks.run(reader: self)
            try await checkNativeLayout?()
            print("PASS: Chromium page, Markdown table/code, inline/display math, native bridge, HTML form submission, script isolation and optimistic-message reconciliation. Screenshot: \(output.path)")
            fflush(stdout)
            if ProcessInfo.processInfo.arguments.contains("--lifecycle-fixture") { print("Checking graceful application quit with an attached RPC process…"); fflush(stdout) }
            NSApp.terminate(nil)
        } catch { fputs("FAIL renderer: \(error.localizedDescription)\n", stderr); exit(1) }
    }

    func page(_ page: CefPage, decidePolicyFor navigation: CefNavigationAction) -> CefNavigationDecision {
        guard let url = navigation.url else { return .cancel }
        if navigation.isMainFrame, url.scheme == "omp", url.host == "reader", url.path == "/index.html" { return .allow }
        if !navigation.isMainFrame, url.absoluteString == "about:srcdoc" || url.absoluteString == "about:blank" { return .allow }
        if navigation.hasUserGesture { Self.openExternal(url) }
        return .cancel
    }
    func page(_ page: CefPage, decideWindowOpenFor request: CefWindowOpenRequest) -> CefWindowOpenDecision {
        if request.hasUserGesture, let url = request.targetURL { Self.openExternal(url) }
        return .deny
    }
    func page(_ page: CefPage, didFailLoad error: CefLoadError) {
        if let url = error.url, url.scheme != "omp" { return }
        loadError = "阅读区加载失败：\(error)"
    }
    func page(_ page: CefPage, didLog message: CefConsoleMessage) {
        if ProcessInfo.processInfo.arguments.contains("--renderer-check") { print("Reader \(message.source):\(message.line): \(message.text)") }
    }
    func page(_ page: CefPage, renderProcessDidTerminate reason: CefTerminationReason) {
        isReady = false; loadError = "阅读区进程已退出。点击重新载入可恢复当前会话。"
    }
    static func openExternal(_ url: URL) {
        guard ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }

    private struct Patch: Encodable {
        let messages: [TranscriptMessage]
        let tools: [String: JSON]
        let removed: [String]
    }
    private struct Snapshot: Encodable {
        let messages: [TranscriptMessage]
        let tools: [String: JSON]
        let context: String
        let runs: [String: JSON]
        let busy: Bool
        let models: [String: String]
    }
    private struct PrependPayload: Encodable {
        let older: [TranscriptMessage]
        let idMap: [String: String]
        let context: String
        let runs: [String: JSON]
    }
}

import AppKit
import SwiftUI
import CefSwiftUI
import CefKit
import OmpCore

@main
enum Launcher {
    @MainActor static func main() {
        if ProcessInfo.processInfo.arguments.contains("--smoke-test") {
            Task { await smokeTest() }
            RunLoop.main.run()
        } else { OmpApp.main() }
    }

    @MainActor private static func smokeTest() async {
        do {
            let launch = try await LaunchEnvironment.discover(inheritShell: false)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("omp-smoke-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            var env = launch.variables
            let agentDirectory = directory.appendingPathComponent("agent")
            try FileManager.default.createDirectory(at: agentDirectory, withIntermediateDirectories: true)
            try """
            providers:
              desktop-smoke:
                baseUrl: http://127.0.0.1:9/v1
                api: openai-completions
                apiKey: not-a-credential
                models:
                  - id: protocol-check
                    contextWindow: 32000
                    maxTokens: 1024
            """.write(to: agentDirectory.appendingPathComponent("models.yml"), atomically: true, encoding: .utf8)
            env["PI_CODING_AGENT_DIR"] = agentDirectory.path
            env["OMP_PROFILE"] = ""; env["PI_PROFILE"] = ""
            let defaults = try await OmpCLI.defaults(executable: launch.executable)
            guard defaults["hideThinkingBlock"]["value"] == .bool(false), defaults["display.toolActivity"]["value"] == .string("detailed") else { throw OmpError("Unexpected built-in display defaults") }
            let written = try await OmpCLI.json(executable: launch.executable, arguments: ["config", "set", "hideThinkingBlock", "true"], cwd: directory.path, environment: env)
            guard written["value"] == .bool(true) else { throw OmpError("Isolated config set failed") }
            let reset = try await OmpCLI.json(executable: launch.executable, arguments: ["config", "reset", "hideThinkingBlock"], cwd: directory.path, environment: env)
            guard reset["value"] == .bool(false) else { throw OmpError("Isolated config reset failed") }
            let client = RPCClient()
            try await client.start(executable: launch.executable, cwd: directory.path, environment: env,
                                   arguments: ["--model", "desktop-smoke/protocol-check", "--no-session", "--no-tools", "--no-extensions", "--no-skills", "--no-rules", "--no-context-files", "--offline", "--no-lsp"])
            let state = try await client.request("get_state")
            let history = try await client.request("get_messages_page", ["limit": .number(10)])
            guard !state["sessionId"].text.isEmpty, history["messages"].array.isEmpty else { throw OmpError("Unexpected smoke-test state") }
            guard await client.stop() else { throw OmpError("Omp did not close gracefully") }
            print("PASS: \(launch.version), RPC v2, state, paged history, isolated config defaults/set/reset, graceful shutdown; no model prompt submitted.")
            exit(0)
        } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
}

struct OmpApp: CefSwiftApp {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    static var runtimeConfiguration: CefRuntime.Configuration {
        var config = CefRuntime.Configuration.embedded
        config.customSchemes = [CefCustomScheme(name: "omp")]
        config.productName = "Omp"
        if ProcessInfo.processInfo.arguments.contains("--renderer-check") {
            config.rootCacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("omp-renderer-check")
        }
        return config
    }
    init() {
        let args = ProcessInfo.processInfo.arguments
        // Dev loop: serve reader assets straight from the source tree so CSS/JS edits
        // can reload without a build (scripts/dev.sh passes this flag).
        let resources: URL
        if let index = args.firstIndex(of: "--dev-resources"), index + 1 < args.count {
            resources = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        } else {
            resources = Bundle.module.resourceURL!.appendingPathComponent("Resources")
        }
        CefRuntime.shared.registerSchemeHandler(scheme: "omp", handler: ReaderSchemeHandler(directory: resources))
    }
    var body: some Scene {
        Window("Omp", id: "main") {
            ContentView(model: model).environment(\.locale, Locale(identifier: "zh_CN")).onAppear { delegate.model = model; delegate.reopenMainWindow = { openWindow(id: "main") } }
                .background(WindowSetup())
        }
        .defaultSize(width: 1180, height: 830)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建会话") { Task { await model.newSession() } }.keyboardShortcut("n").disabled(model.project.isEmpty || model.isConnecting)
                Button("打开项目…", action: model.chooseProject).keyboardShortcut("o").disabled(model.isConnecting)
                Button("恢复会话文件…", action: model.importSessionFile).disabled(model.isConnecting)
            }
            CommandGroup(replacing: .appSettings) { Button("设置…") { model.showingSettings = true }.keyboardShortcut(",") }
            CommandGroup(after: .appInfo) { Button("检查更新…") { AppUpdater.shared.checkForUpdates(userInitiated: true) } }
            CommandGroup(after: .textEditing) {
                if ProcessInfo.processInfo.arguments.contains("--ui-audit") {
                    Button("保存界面检查截图") { Task { try? await DesktopChecks.captureAudit() } }.keyboardShortcut("s", modifiers: [.command, .shift])
                }
                Button("发送消息", action: model.send).keyboardShortcut(.return, modifiers: .command)
                Button("显示或隐藏侧栏") { NotificationCenter.default.post(name: .ompToggleSidebar, object: nil) }.keyboardShortcut("b")
                Button("查找会话") { NotificationCenter.default.post(name: .ompFind, object: nil) }.keyboardShortcut("f")
                Button("工作区文件") { model.showRightPanel("files") }.keyboardShortcut("p")
                Button("重新载入阅读区") { model.reader.reload() }.keyboardShortcut("r")
                Button("顺便问") { model.showRightPanel("btw") }
                Button("导出 Markdown…", action: model.exportMarkdown)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    var reopenMainWindow: (() -> Void)?
    private var isClosing = false
    private var approvedClose = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.arguments.contains("--renderer-check") {
            NSApp.setActivationPolicy(.accessory)
            return
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = sender.windows.first(where: { $0.frameAutosaveName == "Omp.main" }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            reopenMainWindow?()
        }
        sender.activate(ignoringOtherApps: true)
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !approvedClose else { return .terminateNow }
        guard !isClosing else { return .terminateCancel }
        guard let model, model.hasRunningRPC else { return .terminateNow }
        isClosing = true
        Task {
            let closed = await model.shutdown()
            if closed { approvedClose = true; sender.terminate(nil) }
            else {
                isClosing = false
                model.error = "Omp 仍在保存或清理任务。请稍候再次退出，避免中断会话写入。"
            }
        }
        // CEF calls terminate from a main-queue block. AppKit’s deferred-quit loop
        // cannot re-enter that queue to run the Task that saves Omp. Return first.
        return .terminateCancel
    }
}

private struct WindowSetup: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        configure(view, initial: true)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        configure(view, initial: false)
    }
    private func configure(_ view: NSView, initial: Bool) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            if ProcessInfo.processInfo.arguments.contains("--renderer-check") {
                if initial { window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000)) }
                return
            }
            if initial {
                window.setFrameAutosaveName("Omp.main")
                if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) { window.center() }
            }
            if window.isMovableByWindowBackground { window.isMovableByWindowBackground = false }
            if window.toolbarStyle != .unifiedCompact { window.toolbarStyle = .unifiedCompact }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
            if window.isOpaque { window.isOpaque = false }
            if window.backgroundColor != .clear { window.backgroundColor = .clear }
        }
    }
}

extension Notification.Name { static let ompToggleSidebar = Notification.Name("Omp.toggleSidebar"); static let ompFind = Notification.Name("Omp.find") }

/// Omp's own reader files change with every build; the CEF profile cache is persistent,
/// so serving them with `no-store` guarantees the UI never runs stale CSS/JS. Vendored
/// assets (MathJax, highlight.js, …) keep their normal cache behavior.
struct ReaderSchemeHandler: CefSchemeHandler {
    private let base: CefDirectorySchemeHandler
    init(directory: URL) { base = CefDirectorySchemeHandler(directory: directory) }
    func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        if let preview = await PreviewScheme.response(for: request) { return preview }
        var response = await base.response(for: request)
        let name = request.url?.lastPathComponent ?? ""
        if ["index.html", "reader.css", "reader.js", "math-config.js", "aside.html", "aside.css", "aside.js", "highlight-client.js", "highlight-worker.js"].contains(name) {
            response.headers["Cache-Control"] = "no-store, must-revalidate"
            response.headers["Pragma"] = "no-cache"
        }
        return response
    }
}

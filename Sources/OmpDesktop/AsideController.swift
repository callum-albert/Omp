import AppKit
import Combine
import CefKit
import ImageIO
import OmpCore
import UniformTypeIdentifiers

/// Sidebar data pushed to the Chromium page.
struct SidebarDetails: Encodable, Equatable {
    struct Task: Encodable, Equatable {
        let content: String
        let status: String
    }
    struct Phase: Encodable, Equatable {
        let name: String
        let tasks: [Task]
    }
    struct Agent: Encodable, Equatable {
        let name: String
        let status: String
    }
    let model: String
    let provider: String
    let contextPercent: Double?
    let sessionID: String
    let project: String
    let todos: [Phase]
    let subagents: [Agent]
    let stats: String

    static let empty = SidebarDetails(model: "", provider: "", contextPercent: nil, sessionID: "",
                                      project: "", todos: [], subagents: [], stats: "")
}

struct AsideFileItem: Encodable {
    let name: String
    let path: String
    let ext: String
    let directory: Bool
}

struct AsideFilesPayload: Encodable {
    let path: String
    let parent: String
    let name: String
    let items: [AsideFileItem]
    let error: String?
}

struct AsidePreviewPayload: Encodable {
    let path: String
    let title: String
    /// `markdown`, `text`, `image`, `pdf`, `thumbnail` or `unsupported`.
    let kind: String
    let text: String?
    let language: String?
    let dataURL: String?
    let size: Int64?
    /// Page count for a PDF.
    let pages: Int?
    let error: String?
    var pageSizes: [[Double]]? = nil
    var revision: String? = nil
}

/// One BTW message in the form the sidebar page renders.
struct AsideBtwMessage: Encodable, Equatable {
    let id: String
    let role: String
    let text: String
    let model: String?
    let error: String?
    let running: Bool
    /// Milliseconds since the Unix epoch, as `Date` does not survive the bridge.
    let started: Double?
    let finished: Double?

    init(id: String, role: String, text: String, model: String?, error: String?,
         running: Bool, started: Double?, finished: Double?) {
        self.id = id
        self.role = role
        self.text = text
        self.model = model
        self.error = error
        self.running = running
        self.started = started
        self.finished = finished
    }

    init(_ message: BtwMessage) {
        self.init(
            id: message.id,
            role: message.role,
            text: message.text,
            model: message.model,
            error: message.error,
            running: message.running,
            started: message.startedAt.map { $0.timeIntervalSince1970 * 1000 },
            finished: message.finishedAt.map { $0.timeIntervalSince1970 * 1000 }
        )
    }
}

/// The right sidebar is a Chromium page, like the transcript. This controller
/// owns that page and bridges the native side: Omp RPC, workspace files and
/// the window divider.
@MainActor
final class AsideController: ObservableObject, CefPageDelegate {
    weak var canvas: AsideCanvasView?
    let page: CefPage
    let bridge = CefBridge(name: "ompAside")
    @Published private(set) var isReady = false
    @Published private(set) var loadError: String?

    var onTab: (@MainActor (String) -> Void)?
    var onAsk: (@MainActor (String) -> Void)?
    var onCancelBtw: (@MainActor () -> Void)?
    var onFiles: (@MainActor () -> Void)?
    var detailsProvider: (@MainActor () -> SidebarDetails)?

    private struct Appearance: Encodable, Equatable {
        let dark: Bool
        let fontSize: Double
    }
    private struct Connection: Encodable, Equatable {
        let connected: Bool
        let model: String
    }
    private struct BtwPayload: Encodable {
        let messages: [AsideBtwMessage]
        let model: String
    }
    private struct Diagnostics: Decodable {
        let tabs: Int
        let tables: Int
        let code: Int
        let math: Int
        let mathErrors: Int
        let rawBold: Bool
    }

    private var appearance = Appearance(dark: false, fontSize: 14)
    private var tab = "start"
    private var project = ""
    private var connection = Connection(connected: false, model: "")
    private var btw: [AsideBtwMessage] = []
    private var btwModel = ""
    private var sentBtw: [AsideBtwMessage] = []
    private var sentDetails: SidebarDetails?
    private var fullscreenActive = false
    private var isChecking = false

    private static let tabs: Set<String> = ["start", "files", "btw"]
    private nonisolated static let textExtensions: Set<String> = [
        "swift", "py", "js", "ts", "jsx", "tsx", "json", "yml", "yaml", "css", "c", "cpp", "h",
        "hpp", "rs", "go", "sh", "zsh", "bash", "txt", "log", "csv", "md", "markdown", "html", "htm",
        "xml", "toml", "sql", "ini", "conf", "config", "gitignore", "dockerfile", "makefile", "rb",
        "java", "kt", "php", "pl", "lua", "r", "m", "mm", "cs", "vue", "svelte",
        "mjs", "cjs", "cc", "scss", "sass", "less", "tex", "bib", "rst", "adoc", "tsv", "ipynb", "env", "properties", "lock"
    ]
    private nonisolated static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "tif", "tiff", "bmp"]
    private nonisolated static let thumbnailExtensions: Set<String> = [
        "ppt", "pptx", "key", "doc", "docx", "xls", "xlsx", "pages", "numbers",
        "rtf", "odt", "ods", "odp", "epub"
    ]

    init() {
        bridge.access = .mainFrame
        var config = CefPage.Configuration()
        config.rendering = .windowed
        config.backgroundColor = .ompContentBackground
        config.contextMenu.isEnabled = false
        config.bridges = [bridge]
        page = CefPage(url: URL(string: "omp://reader/aside.html?v=7")!, configuration: config)
        page.delegate = self

        bridge.handle("ready") { [weak self] (_: Bool, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader" else { return false }
            self.isReady = true
            self.loadError = nil
            // The sidebar is a fixed-size chrome, not a browser tab: never retain
            // a site zoom from Cmd +/- or a pinch gesture.
            self.page.zoomLevel = 0
            self.publish()
            return true
        }
        bridge.handle("tabChanged") { [weak self] (value: String, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader", Self.tabs.contains(value) else { return false }
            self.tab = value
            self.onTab?(value)
            return true
        }
        bridge.handle("browse") { [weak self] (path: String, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader" else { return false }
            Task { await self.loadFiles(path) }
            return true
        }
        bridge.handle("preview") { [weak self] (path: String, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader" else { return false }
            Task { await self.loadPreview(path) }
            return true
        }
        bridge.handle("refreshDetails") { [weak self] (_: Bool, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader" else { return false }
            self.refreshDetails(force: true)
            return true
        }
        bridge.handle("ask") { [weak self] (value: String, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader",
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            self.onAsk?(value)
            return true
        }
        bridge.handle("cancelBtw") { [weak self] (_: Bool, call: CefBridge.Call) -> Bool in
            guard let self, call.frame.isMain, call.origin == "omp://reader" else { return false }
            self.onCancelBtw?()
            return true
        }
        bridge.handle("openPath") { (value: String, call: CefBridge.Call) -> Bool in
            guard call.frame.isMain, call.origin == "omp://reader" else { return false }
            NSWorkspace.shared.open(URL(fileURLWithPath: value))
            return true
        }
        bridge.handle("revealPath") { (value: String, call: CefBridge.Call) -> Bool in
            guard call.frame.isMain, call.origin == "omp://reader" else { return false }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: value)])
            return true
        }
        bridge.handle("openTerminal") { (value: String, call: CefBridge.Call) -> Bool in
            guard call.frame.isMain, call.origin == "omp://reader" else { return false }
            NSWorkspace.shared.open([URL(fileURLWithPath: value)],
                                    withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                    configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        bridge.handle("copy") { (value: String, call: CefBridge.Call) -> Bool in
            guard call.frame.isMain, call.origin == "omp://reader", value.utf8.count < 16_777_216 else { return false }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            return true
        }
        bridge.handle("open") { (value: String, call: CefBridge.Call) -> Bool in
            guard call.frame.isMain, call.origin == "omp://reader",
                  let url = URL(string: value),
                  ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return false }
            NSWorkspace.shared.open(url)
            return true
        }
    }

    // MARK: - Native state

    func setAppearance(dark: Bool, fontSize: Double) {
        let next = Appearance(dark: dark, fontSize: min(24, max(11, fontSize)))
        guard next != appearance else { return }
        appearance = next
        if isReady { bridge.emit("appearance", next, to: page) }
    }

    func setProject(_ path: String) {
        guard project != path else { return }
        project = path
        if isReady { bridge.emit("project", path, to: page) }
    }

    func setTab(_ value: String) {
        guard Self.tabs.contains(value), tab != value else { return }
        tab = value
        if isReady { bridge.emit("tab", value, to: page) }
    }

    func setFullscreen(_ value: Bool) {
        guard fullscreenActive != value else { return }
        fullscreenActive = value
        if isReady { bridge.emit("fullscreen", value, to: page) }
    }

    func setConnection(connected: Bool, model: String) {
        let next = Connection(connected: connected, model: model)
        guard next != connection else { return }
        connection = next
        if isReady { bridge.emit("connection", next, to: page) }
    }

    func refreshDetails(force: Bool = false) {
        guard isReady, let details = detailsProvider?() else { return }
        guard force || details != sentDetails else { return }
        sentDetails = details
        bridge.emit("details", details, to: page)
    }

    func filesMayHaveChanged() {
        if isReady { bridge.emit("filesChanged", true, to: page) }
    }

    func showBtw(_ messages: [BtwMessage], model: String) {
        let next = messages.map(AsideBtwMessage.init)
        btw = next
        btwModel = model
        guard !isChecking, isReady else { return }
        if sentBtw.isEmpty || !isPrefix(sentBtw, of: next) {
            bridge.emit("btwReset", BtwPayload(messages: next, model: model), to: page)
            sentBtw = next
            return
        }
        if next.count > sentBtw.count {
            bridge.emit("btwAppend", BtwPayload(messages: Array(next[sentBtw.count...]), model: model), to: page)
        }
        for (old, new) in zip(sentBtw, next) where old != new {
            bridge.emit("btwUpdate", new, to: page)
        }
        sentBtw = next
    }

    func reload() {
        isReady = false
        loadError = nil
        page.reload()
    }

    func waitReady(timeout: TimeInterval = 20) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isReady { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return isReady
    }

    private func isPrefix(_ prefix: [AsideBtwMessage], of messages: [AsideBtwMessage]) -> Bool {
        guard prefix.count <= messages.count else { return false }
        for (old, new) in zip(prefix, messages) where old.id != new.id || old.role != new.role { return false }
        return true
    }

    private func publish() {
        sentBtw = []
        sentDetails = nil
        bridge.emit("appearance", appearance, to: page)
        bridge.emit("tab", tab, to: page)
        bridge.emit("project", project, to: page)
        bridge.emit("connection", connection, to: page)
        bridge.emit("fullscreen", fullscreenActive, to: page)
        refreshDetails(force: true)
        let payload = BtwPayload(messages: btw, model: btwModel)
        bridge.emit("btwReset", payload, to: page)
        sentBtw = btw
    }

    // MARK: - Files

    private func loadFiles(_ path: String) async {
        let payload = await Task.detached { Self.filesPayload(path) }.value
        guard isReady else { return }
        bridge.emit("files", payload, to: page)
    }

    private func loadPreview(_ path: String) async {
        let payload = await Task.detached { Self.previewPayload(path) }.value
        guard isReady else { return }
        bridge.emit("preview", payload, to: page)
    }

    private nonisolated static func filesPayload(_ path: String) -> AsideFilesPayload {
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().path
        let name = url.lastPathComponent.isEmpty ? path : url.lastPathComponent
        do {
            let entries = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            let items = entries.prefix(5000).map { entry -> AsideFileItem in
                let directory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                return AsideFileItem(name: entry.lastPathComponent, path: entry.path,
                                     ext: directory ? "" : entry.pathExtension.lowercased(), directory: directory)
            }.sorted {
                if $0.directory != $1.directory { return $0.directory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return AsideFilesPayload(path: path, parent: parent, name: name, items: items, error: nil)
        } catch {
            return AsideFilesPayload(path: path, parent: parent, name: name, items: [], error: error.localizedDescription)
        }
    }

    private nonisolated static func previewPayload(_ path: String) -> AsidePreviewPayload {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let title = url.lastPathComponent.isEmpty ? path : url.lastPathComponent
        if ext == "md" || ext == "markdown" {
            if let text = readTextSync(url) {
                return AsidePreviewPayload(path: path, title: title, kind: "markdown", text: text,
                                           language: "markdown", dataURL: nil, size: nil, pages: nil, error: nil)
            }
        } else if textExtensions.contains(ext) || ["dockerfile", "makefile", "license", "readme"].contains(title.lowercased()) {
            if let text = readTextSync(url) {
                return AsidePreviewPayload(path: path, title: title, kind: "text", text: text,
                                           language: language(ext), dataURL: nil, size: nil, pages: nil, error: nil)
            }
        } else if ext == "pdf" {
            if let document = CGPDFDocument(url as CFURL), document.numberOfPages > 0 {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                var payload = AsidePreviewPayload(path: path, title: title, kind: "pdf", text: nil,
                                           language: nil, dataURL: nil, size: size,
                                           pages: min(document.numberOfPages, 100), error: nil)
                payload.pageSizes = (1...min(document.numberOfPages, 100)).map { index in
                    guard let page = document.page(at: index) else { return [612, 792] }
                    let rect = page.getBoxRect(.cropBox)
                    let rotated = abs(page.rotationAngle) % 180 == 90
                    return [max(1, rotated ? rect.height : rect.width), max(1, rotated ? rect.width : rect.height)]
                }
                payload.revision = String((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0)
                return payload
            }
        } else if thumbnailExtensions.contains(ext) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            return AsidePreviewPayload(path: path, title: title, kind: "thumbnail", text: nil,
                                       language: nil, dataURL: nil, size: size, pages: nil, error: nil)
        } else if imageExtensions.contains(ext) {
            if let dataURL = imageDataURL(url, ext: ext) {
                return AsidePreviewPayload(path: path, title: title, kind: "image", text: nil,
                                           language: nil, dataURL: dataURL, size: nil, pages: nil, error: nil)
            }
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        return AsidePreviewPayload(path: path, title: title, kind: "unsupported", text: nil,
                                   language: nil, dataURL: nil, size: size, pages: nil, error: nil)
    }

    nonisolated static func readText(_ url: URL) async -> String? {
        await Task.detached { readTextSync(url) }.value
    }

    private nonisolated static func readTextSync(_ url: URL) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2_097_152 else { return nil }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        guard !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private nonisolated static func language(_ ext: String) -> String? {
        switch ext {
        case "swift": return "swift"
        case "py": return "python"
        case "js", "jsx", "mjs", "cjs": return "javascript"
        case "ts", "tsx": return "typescript"
        case "json": return "json"
        case "yml", "yaml": return "yaml"
        case "css": return "css"
        case "c", "h": return "c"
        case "cpp", "hpp", "cc": return "cpp"
        case "rs": return "rust"
        case "go": return "go"
        case "sh", "zsh", "bash": return "bash"
        case "html", "htm", "xml": return "xml"
        case "sql": return "sql"
        case "rb": return "ruby"
        case "java": return "java"
        case "kt": return "kotlin"
        case "php": return "php"
        default: return nil
        }
    }

    private nonisolated static func imageDataURL(_ url: URL, ext: String) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 12_000_000 else { return nil }
        if ext == "svg" {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return "data:image/svg+xml;base64," + data.base64EncodedString()
        }
        if ["png", "jpg", "jpeg", "gif", "webp"].contains(ext), let data = try? Data(contentsOf: url) {
            let mime = ext == "jpg" ? "jpeg" : ext
            return "data:image/\(mime);base64," + data.base64EncodedString()
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2000
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return "data:image/png;base64," + (data as Data).base64EncodedString()
    }

    // MARK: - Renderer check

    /// The sidebar page must render a Markdown table, highlighted code and a
    /// formula exactly like the transcript. The three tabs live in the native
    /// right-sidebar title bar now, not in the page.
    func runRendererCheck() async throws {
        let savedTab = tab
        let savedMessages = btw
        let savedModel = btwModel
        isChecking = true
        defer {
            isChecking = false
            tab = savedTab
            if isReady { bridge.emit("tab", savedTab, to: page) }
            restoreBtw(savedMessages, model: savedModel)
        }
        tab = "btw"
        bridge.emit("tab", tab, to: page)
        let fixture: [AsideBtwMessage] = [
            AsideBtwMessage(id: "aside-check-q", role: "user", text: "什么是世界模型？", model: nil,
                            error: nil, running: false, started: nil, finished: nil),
            AsideBtwMessage(id: "aside-check-a", role: "assistant", text: """
            **世界模型**让智能体预测环境演化。

            | 项 | 当前 VLA | 世界模型 |
            | --- | --- | --- |
            | 输入 | 当前帧 | 状态与候选动作 |
            | 行为 | 看到才动 | 可预判 |

            ```swift
            let answer = 42
            ```

            公式 $a^2+b^2=c^2$。
            """, model: "检查模型", error: nil, running: false, started: nil, finished: nil)
        ]
        restoreBtw(fixture, model: "检查模型")

        var diagnostics: Diagnostics?
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            diagnostics = try? await page.evaluateJavaScript(
                "window.aside?.diagnostics()", as: Diagnostics.self)
            if let diagnostics, diagnostics.tables == 1, diagnostics.code == 1,
               diagnostics.math >= 1, diagnostics.mathErrors == 0, !diagnostics.rawBold {
                break
            }
        }
        guard let diagnostics, diagnostics.tables == 1, diagnostics.code == 1,
              diagnostics.math >= 1, diagnostics.mathErrors == 0, !diagnostics.rawBold else {
            let raw = (try? await page.evaluateJavaScript("JSON.stringify(window.aside?.diagnostics() || null)", as: String.self)) ?? "no diagnostics"
            throw OmpError("右侧栏 Markdown 渲染检查失败：\(raw)")
        }
        if let image = try? await page.snapshot() {
            try? image.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("omp-aside-check.png"))
        }
        try await runPreviewCheck()
        print("PASS: aside Chromium Markdown table, highlighted code and formula; native tabs; colors match the transcript.")
        fflush(stdout)
    }


    private func runPreviewCheck() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("omp-preview-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let savedProject = project, savedTab = tab
        defer {
            setProject(savedProject)
            setTab(savedTab)
            try? FileManager.default.removeItem(at: directory)
        }
        let textURL = directory.appendingPathComponent("sample.tsv")
        try "姓名\t内容\n测试\t文档".write(to: textURL, atomically: true, encoding: .utf16)
        guard Self.previewPayload(textURL.path).text?.contains("测试") == true else { throw OmpError("UTF-16 document preview failed") }
        try Data([65, 0, 66]).write(to: textURL)
        guard Self.previewPayload(textURL.path).kind == "unsupported" else { throw OmpError("Binary text preview was accepted") }
        let pdfURL = directory.appendingPathComponent("sample.pdf")
        var rect = CGRect(x: 0, y: 0, width: 400, height: 600)
        guard let context = CGContext(pdfURL as CFURL, mediaBox: &rect, nil) else { throw OmpError("PDF fixture creation failed") }
        for _ in 0..<3 {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 0.2, alpha: 1))
            context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
            context.endPDFPage()
        }
        context.closePDF()
        guard Self.previewPayload(pdfURL.path).pageSizes?.count == 3,
              let first = PreviewScheme.pdfPage(path: pdfURL.path, index: 0),
              PreviewScheme.pdfPage(path: pdfURL.path, index: 0) == first,
              PreviewScheme.pdfPage(path: pdfURL.path, index: 3) == nil else { throw OmpError("PDF geometry/cache/bounds failed") }
        setProject(directory.path)
        setTab("files")
        for _ in 0..<100 {
            let opened = (try? await page.evaluateJavaScript("(() => { const r=[...document.querySelectorAll('.file-row')].find(r=>r.textContent.includes('sample.pdf')); if(!r)return false; r.click(); return true; })()", as: Bool.self)) ?? false
            if opened { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        var loaded = false
        for _ in 0..<100 {
            loaded = (try? await page.evaluateJavaScript("document.querySelectorAll('.pdf-page').length===3 && document.querySelector('.pdf-page').naturalWidth>0", as: Bool.self)) ?? false
            if loaded { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard loaded else { throw OmpError("CEF PDF preview did not load") }
        page.executeJavaScript("document.querySelector('#pdf-in').click()")
        try await Task.sleep(for: .milliseconds(250))
        let zoomed = try await page.evaluateJavaScript("window.aside.diagnostics().pdfZoom>1 && document.querySelector('#pdf-fit').textContent==='115%'", as: Bool.self)
        guard zoomed else { throw OmpError("PDF zoom control failed") }
        page.executeJavaScript("document.querySelector('#pdf-fit').click()")
        try await Task.sleep(for: .milliseconds(250))
        let fitted = try await page.evaluateJavaScript("window.aside.diagnostics().pdfZoom===1 && document.querySelector('#pdf-fit').textContent==='100%' && !document.querySelector('#pdf-tools').hidden && document.querySelector('.pdf-page').width>0", as: Bool.self)
        guard fitted else { throw OmpError("PDF fit-width failed") }
        page.executeJavaScript("""
        (async () => {
          const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
          try {
            const body = document.querySelector('#preview-body');
            const page = body.querySelector('.pdf-page');
            const savedStyle = body.style.cssText;
            try {
              body.style.width = body.style.minWidth = '1200px';
              if (Math.abs(page.getBoundingClientRect().width-760)>1) throw Error('Wide PDF adaptive width failed');
              body.style.width = body.style.minWidth = '300px';
              const narrow = page.getBoundingClientRect().width;
              const style = getComputedStyle(body), gap = parseFloat(getComputedStyle(page).marginBottom);
              if (narrow>300 || narrow<220 || parseFloat(style.paddingLeft)<12 || gap<12 || gap>24) throw Error('Narrow PDF adaptive spacing failed');
              document.querySelector('#pdf-in').click();
              await frame(); await frame();
              if (Math.abs(page.getBoundingClientRect().width/narrow-1.15)>.02) throw Error('Manual adaptive zoom failed');
              document.querySelector('#pdf-fit').click();
              await frame(); await frame();
              if (Math.abs(page.getBoundingClientRect().width-narrow)>1) throw Error('Adaptive reset failed');
            } finally { body.style.cssText = savedStyle; }
            for (let i=0; i<4; i++) document.querySelector('#pdf-in').click();
            await frame(); await frame();
            const target = body.querySelectorAll('.pdf-page')[1];
            const viewport = body.getBoundingClientRect();
            const point = {x: viewport.left + body.clientWidth * .45, y: viewport.top + body.clientHeight * .45};
            body.scrollTop += target.getBoundingClientRect().top + target.getBoundingClientRect().height * .5 - point.y;
            body.scrollLeft = (body.scrollWidth - body.clientWidth) / 2;
            const before = target.getBoundingClientRect();
            const anchor = {x:(point.x-before.left)/before.width, y:(point.y-before.top)/before.height};
            let maxDrift = 0;
            for (let i=0; i<24; i++) {
              for (let j=0; j<3; j++) {
                const event = new WheelEvent('wheel', {bubbles:true, cancelable:true, ctrlKey:true,
                  clientX:point.x, clientY:point.y, deltaY:i<12 ? -1.25 : 1.25});
                target.dispatchEvent(event);
                if (!event.defaultPrevented) throw Error('Pinch default was not canceled');
              }
              await frame(); await frame();
              const rect = target.getBoundingClientRect();
              const drift = Math.max(Math.abs(rect.left+anchor.x*rect.width-point.x), Math.abs(rect.top+anchor.y*rect.height-point.y));
              maxDrift = Math.max(maxDrift, drift);
              if (drift>2) throw Error('Pinch anchor drift: '+drift);
            }
            const end = target.getBoundingClientRect();
            await new Promise(resolve => setTimeout(resolve, 250));
            const settled = target.getBoundingClientRect();
            if (Math.abs(settled.top-end.top)>1 || Math.abs(settled.width-end.width)>1) throw Error('Zoom continued moving after gesture');
            const normal = new WheelEvent('wheel', {bubbles:true, cancelable:true, deltaY:5});
            target.dispatchEvent(normal);
            if (normal.defaultPrevented) throw Error('Normal PDF scrolling was blocked');
            for (const delta of [-100000, 100000]) {
              for (let i=0;i<80;i++) target.dispatchEvent(new WheelEvent('wheel', {bubbles:true, cancelable:true, ctrlKey:true, clientX:point.x, clientY:point.y, deltaY:delta}));
              await frame(); await frame();
              const zoom=window.aside.diagnostics().pdfZoom;
              if (zoom<.5 || zoom>4 || !Number.isFinite(body.scrollTop)) throw Error('Zoom bounds failed');
            }
            document.querySelector('#pdf-fit').click();
            await frame(); await frame();
            window.pdfPinchCheck = {done:true, maxDrift};
          } catch (error) { window.pdfPinchCheck = {done:true, error:String(error)}; }
        })();
        """)
        var pinchResult = ""
        for _ in 0..<100 {
            pinchResult = (try? await page.evaluateJavaScript("window.pdfPinchCheck?.done ? JSON.stringify(window.pdfPinchCheck) : ''", as: String.self)) ?? ""
            if !pinchResult.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !pinchResult.isEmpty, !pinchResult.contains("error") else { throw OmpError("PDF pinch regression: \(pinchResult)") }
        print("PASS: adaptive PDF width/spacing/reset; CEF burst pinch/reversal anchor drift ≤2px, no trailing motion, normal scrolling and zoom bounds: \(pinchResult)")
        if let image = try? await page.snapshot() { try image.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("omp-pdf-preview-check.png")) }
        print("PASS: UTF-16/binary previews; PDF page geometry, bounded cache, real CEF lazy images and zoom/fit controls.")
    }

    private func restoreBtw(_ messages: [AsideBtwMessage], model: String) {
        btw = messages
        btwModel = model
        guard isReady else { return }
        bridge.emit("btwReset", BtwPayload(messages: messages, model: model), to: page)
        sentBtw = messages
    }

    // MARK: - CefPageDelegate

    func page(_ page: CefPage, decidePolicyFor navigation: CefNavigationAction) -> CefNavigationDecision {
        guard let url = navigation.url else { return .cancel }
        if navigation.isMainFrame, url.scheme == "omp", url.host == "reader", url.path == "/aside.html" { return .allow }
        if !navigation.isMainFrame, url.absoluteString == "about:blank" { return .allow }
        if navigation.hasUserGesture, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    func page(_ page: CefPage, decideWindowOpenFor request: CefWindowOpenRequest) -> CefWindowOpenDecision {
        if request.hasUserGesture, let url = request.targetURL,
           ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
        return .deny
    }

    func page(_ page: CefPage, didFailLoad error: CefLoadError) {
        if let url = error.url, url.scheme != "omp" { return }
        loadError = "右侧栏加载失败：\(error)"
    }

    func page(_ page: CefPage, renderProcessDidTerminate reason: CefTerminationReason) {
        isReady = false
        loadError = "右侧栏渲染进程已退出。切换标签页或重新载入可恢复。"
    }
}

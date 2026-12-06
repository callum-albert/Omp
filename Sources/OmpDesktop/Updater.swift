import AppKit
import Combine
import OmpCore

@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(GitHubRelease)
        case downloading(GitHubRelease, Double?)
        case installing(GitHubRelease)
        case readyToRestart(GitHubRelease)
        case failed(String)
    }

    @Published var state: State = .idle

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.5"
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    private init() {}

    func checkForUpdates(userInitiated: Bool = true) {
        guard !isBusy else { return }
        state = .checking
        Task { await fetchLatestRelease(userInitiated: userInitiated) }
    }

    private func fetchLatestRelease(userInitiated: Bool) async {
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/callum-albert/Omp/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("OmpDesktop/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw OmpError("GitHub 返回了无效响应。") }
            guard (200..<300).contains(http.statusCode) else { throw OmpError("GitHub 返回 HTTP \(http.statusCode)。") }
            if let object = try? JSONSerialization.jsonObject(with: data),
               let json = object as? [String: Any],
               (json["draft"] as? Bool) == true || (json["prerelease"] as? Bool) == true {
                state = .upToDate(currentVersion)
                if userInitiated { presentUpToDate() }
                return
            }
            let release = try UpdateFeed.parseLatestRelease(data: data)
            guard UpdateFeed.isUpdateAvailable(currentVersion: currentVersion, latest: release) else {
                state = .upToDate(currentVersion)
                if userInitiated { presentUpToDate() }
                return
            }
            state = .available(release)
            if userInitiated { presentAvailable(release) }
        } catch {
            let message = error.localizedDescription
            state = .failed(message)
            if userInitiated {
                presentAlert(title: "检查更新失败", message: message, buttons: ["好"])
            }
        }
    }

    func installUpdate(_ release: GitHubRelease) {
        switch state {
        case .checking, .downloading, .installing: return
        default: break
        }
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            let message = "当前以开发模式运行，请前往 GitHub Releases 手动下载安装。"
            state = .failed(message)
            openReleaseAlert(title: "无法自动更新", message: message, release: release)
            return
        }
        guard let asset = UpdateFeed.preferredAsset(from: release) else {
            let message = "该版本没有找到可用的 macOS 安装包。"
            state = .failed(message)
            openReleaseAlert(title: "无法自动更新", message: message, release: release)
            return
        }
        Task { await downloadAndInstall(release, asset: asset, bundleURL: bundleURL) }
    }

    func restartToApplyUpdate() {
        let bundlePath = Bundle.main.bundleURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.6; open -n \"$1\"", "_", bundlePath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            let message = "无法重新启动应用：\(error.localizedDescription)"
            state = .failed(message)
            presentAlert(title: "重启失败", message: message, buttons: ["好"])
            return
        }
        NSApp.terminate(nil)
    }

    private func downloadAndInstall(_ release: GitHubRelease, asset: GitHubReleaseAsset, bundleURL: URL) async {
        state = .downloading(release, nil)
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("OmpUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: workspace) }
            let (downloaded, response) = try await URLSession.shared.download(from: asset.downloadURL)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw OmpError("下载安装包失败（HTTP \(http.statusCode)）。")
            }
            let name = (asset.name as NSString).lastPathComponent
            let package = workspace.appendingPathComponent(name.isEmpty ? "Omp-update" : name)
            try FileManager.default.moveItem(at: downloaded, to: package)
            state = .downloading(release, 1)
            state = .installing(release)
            try await Task.detached(priority: .userInitiated) {
                try Self.install(package: package, into: bundleURL, workspace: workspace)
            }.value
            state = .readyToRestart(release)
            let decision = presentAlert(title: "更新已就绪", message: "Omp \(release.tagName) 已安装，需要重启应用以生效。", buttons: ["立即重启", "稍后"])
            if decision == .alertFirstButtonReturn { restartToApplyUpdate() }
        } catch {
            let message = error.localizedDescription
            state = .failed(message)
            presentAlert(title: "更新失败", message: message, buttons: ["好"])
        }
    }

    private func presentUpToDate() {
        presentAlert(title: "当前已是最新版本", message: "Omp \(currentVersion) 已是最新版本。", buttons: ["好"])
    }

    private func presentAvailable(_ release: GitHubRelease) {
        let notes = release.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = notes.isEmpty ? "Omp \(release.tagName) 已发布。" : releaseNotesPreview(notes)
        let response = presentAlert(title: "发现新版本 \(release.tagName)", message: message, buttons: ["立即更新", "稍后", "在 GitHub 查看"])
        switch response {
        case .alertFirstButtonReturn: installUpdate(release)
        case .alertThirdButtonReturn: NSWorkspace.shared.open(release.htmlURL)
        default: break
        }
    }

    private func openReleaseAlert(title: String, message: String, release: GitHubRelease) {
        let response = presentAlert(title: title, message: message, buttons: ["在 GitHub 查看", "好"])
        if response == .alertFirstButtonReturn { NSWorkspace.shared.open(release.htmlURL) }
    }

    private func releaseNotesPreview(_ notes: String, limit: Int = 900) -> String {
        guard notes.count > limit else { return notes }
        let prefix = notes.prefix(limit)
        let boundary = prefix.lastIndex(of: "\n") ?? prefix.lastIndex(of: " ")
        let cut = boundary.map { prefix[..<$0] } ?? prefix
        return cut.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n…（完整说明请见 GitHub Releases）"
    }

    @discardableResult
    private func presentAlert(title: String, message: String, buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        for button in buttons { alert.addButton(withTitle: button) }
        return alert.runModal()
    }
}

private func locateApp(in directory: URL) -> URL? {
    let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
    if let omp = contents.first(where: { $0.lastPathComponent == "Omp.app" }) { return omp }
    if let any = contents.first(where: { $0.pathExtension.lowercased() == "app" }) { return any }
    if let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "app" { return url }
    }
    return nil
}

private func runTool(_ path: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let errors = Pipe()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    do {
        try process.run()
    } catch {
        throw OmpError("无法运行 \(URL(fileURLWithPath: path).lastPathComponent)：\(error.localizedDescription)")
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        let detail = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw OmpError(detail.isEmpty ? "\(URL(fileURLWithPath: path).lastPathComponent) 执行失败。" : detail)
    }
}

private extension AppUpdater {
    nonisolated static func install(package: URL, into bundleURL: URL, workspace: URL) throws {
        let sourceApp = try extractApp(from: package, workspace: workspace)
        let parent = bundleURL.deletingLastPathComponent()
        let identifier = UUID().uuidString
        let staging = parent.appendingPathComponent(".OmpUpdate-\(identifier).app", isDirectory: true)
        let backup = parent.appendingPathComponent(".OmpBackup-\(identifier).app", isDirectory: true)
        if FileManager.default.fileExists(atPath: staging.path) { try FileManager.default.removeItem(at: staging) }
        try runTool("/usr/bin/ditto", [sourceApp.path, staging.path])
        try FileManager.default.moveItem(at: bundleURL, to: backup)
        do {
            try FileManager.default.moveItem(at: staging, to: bundleURL)
        } catch {
            try? FileManager.default.moveItem(at: backup, to: bundleURL)
            throw OmpError("无法替换当前应用：\(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: backup)
    }

    nonisolated static func extractApp(from package: URL, workspace: URL) throws -> URL {
        let prepared = workspace.appendingPathComponent("prepared", isDirectory: true)
        try FileManager.default.createDirectory(at: prepared, withIntermediateDirectories: true)
        switch package.pathExtension.lowercased() {
        case "dmg":
            let mount = workspace.appendingPathComponent("mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            try runTool("/usr/bin/hdiutil", ["attach", package.path, "-nobrowse", "-readonly", "-mountpoint", mount.path])
            defer { try? runTool("/usr/bin/hdiutil", ["detach", mount.path, "-quiet"]) }
            guard let app = locateApp(in: mount) else { throw OmpError("安装包中未找到 Omp.app。") }
            let copy = prepared.appendingPathComponent("Omp.app", isDirectory: true)
            try runTool("/usr/bin/ditto", [app.path, copy.path])
            return copy
        case "zip":
            let extracted = workspace.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
            try runTool("/usr/bin/ditto", ["-xk", package.path, extracted.path])
            guard let app = locateApp(in: extracted) else { throw OmpError("压缩包中未找到 Omp.app。") }
            return app
        default:
            throw OmpError("不支持的安装包格式：.\(package.pathExtension)")
        }
    }
}

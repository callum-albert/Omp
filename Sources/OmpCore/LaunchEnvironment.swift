import Foundation

public struct LaunchEnvironment: Sendable {
    public let executable: String
    public let variables: [String: String]
    public let agentDirectory: String
    public let version: String
    public let profile: String

    public static func discover(executablePath: String = "", profile: String = "", inheritShell: Bool = true) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            var env = ProcessInfo.processInfo.environment
            if inheritShell {
                let shell = env["SHELL"] ?? "/bin/zsh"
                let data = try CommandRunner.run(shell, ["-ilc", "exec /usr/bin/env -0"], environment: env)
                for part in data.split(separator: 0) {
                    guard let item = String(data: part, encoding: .utf8), let split = item.firstIndex(of: "=") else { continue }
                    let key = String(item[..<split])
                    guard key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else { continue }
                    env[key] = String(item[item.index(after: split)...])
                }
            }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let search = (env["PATH"] ?? "").split(separator: ":").map(String.init)
                + [home + "/.local/bin", home + "/.bun/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            env["PATH"] = NSOrderedSet(array: search).array.compactMap { $0 as? String }.joined(separator: ":")
            let explicit = (executablePath as NSString).expandingTildeInPath
            let candidates = explicit.isEmpty ? search.map { $0 + "/omp" } : [explicit]
            guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                throw OmpError("找不到本机 Omp。请先安装 omp，或在设置中选择它的可执行文件。")
            }
            if !profile.isEmpty { env["OMP_PROFILE"] = profile }
            let version = String(decoding: try CommandRunner.run(executable, ["--version"], environment: env), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let directory = String(decoding: try CommandRunner.run(executable, ["config", "path"], environment: env), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard directory.hasPrefix("/"), !directory.contains("\n") else { throw OmpError("Omp 未返回有效的配置目录。") }
            return Self(executable: executable, variables: env, agentDirectory: directory, version: version, profile: profile)
        }.value
    }

    public var sessionRoots: [URL] {
        var roots = [URL(fileURLWithPath: agentDirectory).appendingPathComponent("sessions")]
        // Omp's XDG session storage uses its data root; get_state's sessionFile is authoritative.
        let profileName = variables["OMP_PROFILE"] ?? variables["PI_PROFILE"] ?? ""
        if let dataHome = variables["XDG_DATA_HOME"], !dataHome.isEmpty {
            let root = URL(fileURLWithPath: dataHome).appendingPathComponent("omp")
            if profileName.isEmpty { roots.append(root.appendingPathComponent("sessions")) }
            else { roots.append(root.appendingPathComponent("profiles/\(profileName)/sessions")) }
        }
        return roots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

public enum CommandRunner {
    /// Used off the UI thread for bounded local discovery commands, never for model prompts.
    public static func run(_ executable: String, _ arguments: [String], environment: [String: String], timeout: Double = 15) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        process.environment = environment; process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit(); deadline.cancel()
        guard process.terminationStatus == 0 else { throw OmpError("执行 \(URL(fileURLWithPath: executable).lastPathComponent) \(arguments.first ?? "") 失败或超时。") }
        guard output.count <= 1_048_576 else { throw OmpError("本机命令返回的内容过大。") }
        return output
    }
}

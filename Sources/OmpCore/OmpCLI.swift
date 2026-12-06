import Foundation

/// Short official CLI operations, separate from the session-owning RPC process.
public enum OmpCLI {
    public static func defaults(executable: String) async throws -> JSON {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("omp-config-defaults-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await json(executable: executable, arguments: ["config", "list"], cwd: directory.path, environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "PI_CODING_AGENT_DIR": directory.path, "OMP_PROFILE": "", "PI_PROFILE": ""])
    }
    public static func json(executable: String, arguments: [String], cwd: String, environment: [String: String]) async throws -> JSON {
        try await Task.detached(priority: .utility) {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments + ["--json"]
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output; process.standardError = FileHandle.nullDevice
            try process.run()
            let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: deadline)
            defer { deadline.cancel() }
            var data = Data()
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                guard data.count + chunk.count <= 4_194_304 else { process.terminate(); throw OmpError("Omp CLI 输出超过限制") }
                data.append(chunk)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw OmpError("Omp CLI 操作失败：" + arguments.prefix(3).joined(separator: " ")) }
            return try JSONDecoder().decode(JSON.self, from: data)
        }.value
    }
}

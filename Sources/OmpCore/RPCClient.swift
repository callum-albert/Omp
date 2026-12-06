import Foundation

@MainActor
public final class RPCClient {
    public var onEvent: ((JSON) -> Void)?
    public var onExit: ((String) -> Void)?
    public private(set) var running = false
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var errorOutput: FileHandle?
    private var pending: [String: CheckedContinuation<JSON, Error>] = [:]
    private var readyWaiter: CheckedContinuation<JSON, Error>?
    private var readyFrame: JSON?
    private var generation = UUID()
    private var stderrTail = ""
    private var retired: [Process] = []
    public var hasProcess: Bool { process != nil }
    private let readerQueue = DispatchQueue(label: "app.omp.rpc.reader", qos: .userInitiated)
    private let writerQueue = DispatchQueue(label: "app.omp.rpc.writer", qos: .userInitiated)

    public init() {}

    public func start(executable: String, cwd: String, environment: [String: String], arguments: [String] = [], replacing: Bool = false) async throws {
        if process != nil {
            guard replacing else { throw OmpError("Omp is already running") }
            retireForReplacement()
        }
        let token = UUID(); generation = token; readyFrame = nil; stderrTail = ""
        let proc = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        proc.arguments = ["--mode", "rpc-ui", "--cwd", cwd] + arguments
        proc.environment = environment
        proc.standardInput = stdin; proc.standardOutput = stdout; proc.standardError = stderr
        let stdoutHandle = stdout.fileHandleForReading
        let stderrHandle = stderr.fileHandleForReading
        let queue = readerQueue
        proc.terminationHandler = { [weak self] proc in
            // The blocking reader drains stdout before the exit notification reaches the UI.
            queue.async {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == token else { return }
                    let reason = "Omp 已退出（\(proc.terminationStatus)）" + (self.stderrTail.isEmpty ? "" : "\n\(self.stderrTail)")
                    self.fail(OmpError(reason)); self.cleanup(); self.onExit?(reason)
                }
            }
        }
        process = proc; input = stdin.fileHandleForWriting; output = stdout.fileHandleForReading; errorOutput = stderr.fileHandleForReading
        do {
            try proc.run(); running = true
            queue.async { [weak self] in
                let decoder = FrameDecoder()
                do {
                    while true {
                        let bytes = stdoutHandle.availableData
                        if bytes.isEmpty { try decoder.finish(); break }
                        let frames = try decoder.append(bytes)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == token else { return }
                            frames.forEach { self.receive($0) }
                        }
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.fail(error); self.onExit?(error.localizedDescription)
                        Task { await self.stop() }
                    }
                    // Even a broken protocol must drain Omp's final persistence output.
                    while !stdoutHandle.availableData.isEmpty {}
                }
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                while true {
                    let data = stderrHandle.availableData
                    if data.isEmpty { break }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.stderrTail = String((self.stderrTail + String(decoding: data, as: UTF8.self)).suffix(3000))
                    }
                }
            }
            let ready = try await waitForReady()
            guard ready["supportedProtocolVersions"].array.contains(.number(2)) else {
                throw OmpError("此 Omp 版本未提供 RPC v2，请升级 Omp 后重试。")
            }
            _ = try await request("negotiate_protocol", ["protocolVersion": .number(2)])
        } catch { await stop(); throw error }
    }

    public func request(_ command: String, _ fields: [String: JSON] = [:], timeout: Double = 30) async throws -> JSON {
        guard running else { throw OmpError("Omp 尚未连接") }
        let id = UUID().uuidString
        var frame = fields; frame["type"] = .string(command); frame["id"] = .string(id)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do { try send(.object(frame)) }
            catch { pending.removeValue(forKey: id)?.resume(throwing: error) }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.pending.removeValue(forKey: id)?.resume(throwing: OmpError("Omp 命令超时：\(command)"))
            }
        }
    }

    public func send(_ value: JSON) throws {
        guard running, let handle = input else { throw OmpError("Omp 尚未连接") }
        var encoded = try value.encoded(); encoded.append(10)
        let bytes = encoded
        guard bytes.count <= 1_048_576 else { throw OmpError("输入内容超过 RPC 单条消息限制") }
        let token = generation
        writerQueue.async { [weak self] in
            do { try handle.write(contentsOf: bytes) }
            catch {
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token else { return }
                    self.fail(error); self.onExit?(error.localizedDescription)
                    Task { await self.stop() }
                }
            }
        }
    }

    /// Ask the previous process to persist and exit, but do not wait for it: the new
    /// process can start immediately. A fresh generation makes every callback from the
    /// retired process inert, so it cannot clear or corrupt the new connection.
    private func retireForReplacement() {
        if running { try? send(.object(["type": .string("abort")])) }
        generation = UUID()
        let handle = input; input = nil
        writerQueue.async { try? handle?.close() }
        readyFrame = nil
        readyWaiter?.resume(throwing: OmpError("连接已切换")); readyWaiter = nil
        let waiters = pending.values; pending.removeAll()
        waiters.forEach { $0.resume(throwing: OmpError("连接已切换")) }
        guard let old = process else { return }
        process = nil; output = nil; errorOutput = nil
        retired.append(old)
        Task { [weak self] in
            while old.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            old.terminationHandler = nil
            self?.retired.removeAll { $0 === old }
        }
    }

    /// stdin EOF lets Omp flush durable state and dispose extensions before exiting.
    @discardableResult
    public func stop() async -> Bool {
        guard let proc = process else { return true }
        let token = generation
        if running { try? send(.object(["type": .string("abort")])) }
        let handle = input; input = nil
        writerQueue.async { try? handle?.close() }
        for _ in 0..<100 {
            if !proc.isRunning { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Keep the owning process alive if graceful persistence cannot finish.
        if proc.isRunning { return false }
        if generation == token { fail(OmpError("连接已关闭")); cleanup() }
        return true
    }

    private func waitForReady() async throws -> JSON {
        if let readyFrame { return readyFrame }
        return try await withCheckedThrowingContinuation { continuation in
            readyWaiter = continuation
            let token = generation
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard self?.generation == token else { return }
                self?.readyWaiter?.resume(throwing: OmpError("等待 Omp 启动超时")); self?.readyWaiter = nil
            }
        }
    }
    private func receive(_ frame: JSON) {
        if frame["type"].text == "ready" {
            readyFrame = frame; readyWaiter?.resume(returning: frame); readyWaiter = nil
        } else if frame["type"].text == "response", let id = frame["id"].string, let waiter = pending.removeValue(forKey: id) {
            if frame["success"].bool { waiter.resume(returning: frame["data"]) }
            else { waiter.resume(throwing: OmpError(frame["error"].string ?? "Omp 请求失败", code: frame["code"].string)) }
        } else { onEvent?(frame) }
    }
    private func fail(_ error: Error) {
        readyWaiter?.resume(throwing: error); readyWaiter = nil
        let waiters = pending.values; pending.removeAll()
        waiters.forEach { $0.resume(throwing: error) }
    }
    private func cleanup() {
        running = false; output?.readabilityHandler = nil; errorOutput?.readabilityHandler = nil
        try? input?.close(); try? output?.close(); try? errorOutput?.close()
        input = nil; output = nil; errorOutput = nil; process = nil
    }
}

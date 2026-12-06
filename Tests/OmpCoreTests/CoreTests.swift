import Foundation
import OmpCore

@main
struct CoreChecks {
    @MainActor static func main() async throws {
        let checks = CoreChecks()
        try checks.testFragmentedUnicodeAndChunkedFrames()
        try checks.testRefusesCorruptTransport()
        checks.testTranscriptReconcilesPendingAndInterleavedMessages()
        checks.testTranscriptHidesContextOnlyMessages()
        checks.testCommandRankingAndCompletionBoundary()
        checks.testApprovalDefaultsToThisCall()
        try checks.testUpdateVersionAndReleaseParsing()
        try await checks.testReadOnlySessionDiscoveryHandlesTitleSlotAndProjectBoundary()
        try await checks.testTailPreviewAndFastJSON()
        try await checks.testOfficialCLIAndIsolatedDefaults()
        try await checks.testProcessRoundTripAndGracefulShutdown()
        print("PASS: framing, Unicode, corrupt frames, transcript reconciliation, read-only discovery, command ranking, approval defaults, RPC process lifecycle and replacement")
    }
    func testOfficialCLIAndIsolatedDefaults() async throws {
        let source = Bundle.module.url(forResource: "omp-config", withExtension: "py", subdirectory: "Fixtures")!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("omp")
        try FileManager.default.copyItem(at: source, to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let result = try await OmpCLI.json(executable: executable.path, arguments: ["config", "get", "test.enabled"], cwd: directory.path, environment: [:])
        expectTrue(result["value"].bool)
        let defaults = try await OmpCLI.defaults(executable: executable.path)
        expectFalse(defaults["test.enabled"]["value"].bool); expectTrue(defaults["isolated"]["value"].bool)
        do { _ = try await OmpCLI.json(executable: executable.path, arguments: ["invalid"], cwd: directory.path, environment: [:]); fail("Expected CLI refusal") } catch {}
    }

    func testApprovalDefaultsToThisCall() {
        let request: JSON = .object(["options": .array(["Approve Directory: /tmp", "Always Approve Directory: /tmp", "Approve Once", "Deny"].map(JSON.string))])
        expectEqual(DialogChoice.defaultIndex(request), 2)
        let ordinary: JSON = .object(["options": .array([.string("A"), .string("B")]), "initialIndex": .number(1)])
        expectEqual(DialogChoice.defaultIndex(ordinary), 1)
        expectEqual(DialogChoice.defaultIndex(.object(["options": .array([])])), 0)
    }

    func testUpdateVersionAndReleaseParsing() throws {
        expectTrue(SemanticVersion("0.3.5")! < SemanticVersion("v0.3.6")!)
        expectEqual(SemanticVersion("0.3.5"), SemanticVersion("v0.3.5"))
        expectTrue(SemanticVersion("0.3.10")! > SemanticVersion("0.3.9")!)
        expectTrue(SemanticVersion("0.4.0")! > SemanticVersion("0.3.9")!)
        expectEqual(SemanticVersion("v0.3.5-beta.1"), SemanticVersion("0.3.5"))
        expectEqual(SemanticVersion("1.2"), SemanticVersion("1.2.0"))

        let payload = """
        {
          "tag_name": "v0.3.6",
          "name": "Omp 0.3.6",
          "body": "Fixes and improvements.",
          "html_url": "https://github.com/callum-albert/Omp/releases/tag/v0.3.6",
          "draft": false,
          "prerelease": false,
          "assets": [
            {"name": "Omp-0.3.6-macos-arm64.dmg", "browser_download_url": "https://github.com/callum-albert/Omp/releases/download/v0.3.6/Omp-0.3.6-macos-arm64.dmg", "size": 12345678},
            {"name": "Omp-0.3.6-macos-arm64.zip", "browser_download_url": "https://github.com/callum-albert/Omp/releases/download/v0.3.6/Omp-0.3.6-macos-arm64.zip", "size": 8765432}
          ]
        }
        """
        let release = try UpdateFeed.parseLatestRelease(data: Data(payload.utf8))
        expectEqual(release.tagName, "v0.3.6")
        expectEqual(release.version, SemanticVersion("0.3.6")!)
        expectEqual(release.name, "Omp 0.3.6")
        expectEqual(release.body, "Fixes and improvements.")
        expectEqual(release.htmlURL.absoluteString, "https://github.com/callum-albert/Omp/releases/tag/v0.3.6")
        expectEqual(release.assets.count, 2)
        expectEqual(UpdateFeed.preferredAsset(from: release)?.name, "Omp-0.3.6-macos-arm64.dmg")
        let zipOnly = GitHubRelease(tagName: release.tagName, version: release.version, name: release.name, body: release.body, htmlURL: release.htmlURL, assets: [release.assets[1]])
        expectEqual(UpdateFeed.preferredAsset(from: zipOnly)?.name, "Omp-0.3.6-macos-arm64.zip")
        expectTrue(UpdateFeed.isUpdateAvailable(currentVersion: "0.3.5", latest: release))
        expectFalse(UpdateFeed.isUpdateAvailable(currentVersion: "v0.3.6", latest: release))

        expectThrows(try UpdateFeed.parseLatestRelease(data: Data("{}".utf8)))
        expectThrows(try UpdateFeed.parseLatestRelease(data: Data(#"{"tag_name":"nightly","html_url":"https://example.com"}"#.utf8)))
        expectThrows(try UpdateFeed.parseLatestRelease(data: Data(#"{"tag_name":"v0.4.0"}"#.utf8)))
    }

    func testCommandRankingAndCompletionBoundary() {
        let commands: [JSON] = [
            .object(["name": .string("model"), "aliases": .array([.string("m")])]),
            .object(["name": .string("models")]),
            .object(["name": .string("compact")]),
            .object(["name": .string("permissions")])
        ]
        expectEqual(CommandCompletion.matches("/model", commands: commands).first?["name"].text, "model")
        expectEqual(CommandCompletion.matches("/m", commands: commands).first?["name"].text, "model")
        expectEqual(CommandCompletion.matches("/prms", commands: commands).first?["name"].text, "permissions")
        expectTrue(CommandCompletion.matches("/model ", commands: commands).isEmpty)
        expectTrue(CommandCompletion.matches("hello /model", commands: commands).isEmpty)
        expectTrue(CommandCompletion.matches("/zzzz", commands: commands).isEmpty)
    }

    func testFragmentedUnicodeAndChunkedFrames() throws {
        let value: JSON = .object(["type": .string("message_end"), "text": .string("中文∇α🙂")])
        var line = try value.encoded(); line.append(10)
        let decoder = FrameDecoder()
        var output: [JSON] = []
        for byte in line { output += try decoder.append(Data([byte])) }
        expectEqual(output, [value]); try decoder.finish()
        let data = try value.encoded(), split = data.count / 2
        for (index, chunk) in [data.prefix(split), data.suffix(data.count - split)].enumerated() {
            let frame: JSON = .object(["type": .string("rpc_chunk"), "chunkId": .string("one"), "index": .number(Double(index)), "count": .number(2), "byteLength": .number(Double(data.count)), "data": .string(chunk.base64EncodedString())])
            var encoded = try frame.encoded(); encoded.append(10)
            let result = try decoder.append(encoded)
            expectEqual(result, index == 1 ? [value] : [])
        }
        try decoder.finish()
    }

    func testRefusesCorruptTransport() throws {
        let decoder = FrameDecoder()
        let frame: JSON = .object(["type": .string("rpc_chunk"), "chunkId": .string("one"), "index": .number(1), "count": .number(2), "byteLength": .number(4), "data": .string(Data("{}".utf8).base64EncodedString())])
        var bytes = try frame.encoded(); bytes.append(10)
        expectThrows(try decoder.append(bytes))
        expectThrows(try FrameDecoder(maxFrameBytes: 10).append(Data(repeating: 65, count: 11)))
        expectThrows(try FrameDecoder().append(Data([0xff, 10])))
        let truncated = FrameDecoder(); _ = try truncated.append(Data("{\"type\":".utf8))
        expectThrows(try truncated.finish())
    }

    func testTranscriptReconcilesPendingAndInterleavedMessages() {
        var store = TranscriptStore()
        _ = store.addPending("hello")
        _ = store.consume(.object(["type": .string("message_start"), "messageId": .string("user"), "message": .object(["role": .string("user"), "content": .array([.object(["type": .string("text"), "text": .string("hello")])])])]))
        expectEqual(store.messages.count, 1)
        // The optimistic bubble is replaced by the canonical id; the reader must
        // receive the old id as a removal or it would render both.
        expectEqual(store.removedIDs.count, 1)
        expectTrue(store.removedIDs[0].hasPrefix("pending-"))
        for (id, role, text, type) in [("answer", "assistant", "part", "message_start"), ("advisor", "custom", "note", "message_end"), ("answer", "assistant", "complete", "message_end")] {
            _ = store.consume(.object(["type": .string(type), "messageId": .string(id), "message": .object(["role": .string(role), "content": .string(text)])]))
        }
        expectEqual(store.messages.map(\.id), ["user", "answer", "advisor"])
        expectEqual(TranscriptStore.plainText(store.messages[1].message), "complete")
        expectFalse(store.messages[1].streaming)
    }

    func testTranscriptHidesContextOnlyMessages() {
        var store = TranscriptStore()
        let hidden = JSON.object(["role": .string("custom"), "content": .string("<system-reminder>internal</system-reminder>"), "display": .bool(false)])
        let visible = JSON.object(["role": .string("user"), "content": .string("hello")])
        store.reset(history: [hidden, visible])
        expectEqual(store.messages.count, 1)
        expectEqual(TranscriptStore.plainText(store.messages[0].message), "hello")
        _ = store.consume(.object(["type": .string("message_end"), "messageId": .string("hidden-live"), "message": hidden]))
        expectFalse(store.messages.map(\.id).contains("hidden-live"))
    }

    func testReadOnlySessionDiscoveryHandlesTitleSlotAndProjectBoundary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("project"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("project/session.jsonl")
        let fixture = "{\"type\":\"title\",\"title\":\"论文与公式\"}\n{\"type\":\"session\",\"id\":\"one\",\"cwd\":\"/tmp/project\"}\n{\"type\":\"message\",\"message\":{\"role\":\"user\",\"content\":\"hello\"}}\n"
        try fixture.write(to: file, atomically: true, encoding: .utf8)
        // Omp's resume picker hides session files that never received a message; so does discovery.
        let empty = root.appendingPathComponent("project/empty.jsonl")
        try "{\"type\":\"title\",\"title\":\"\"}\n{\"type\":\"session\",\"id\":\"empty\",\"cwd\":\"/tmp/project\"}\n".write(to: empty, atomically: true, encoding: .utf8)
        let before = try Data(contentsOf: file)
        let sessions = await SessionIndex.list(roots: [root, root], cwd: "/tmp/project")
        expectEqual(sessions.count, 1); expectEqual(sessions.first?.title, "论文与公式")
        let unrelated = await SessionIndex.list(roots: [root], cwd: "/tmp/another")
        let all = await SessionIndex.list(roots: [root])
        expectEqual(all.count, 1)
        expectEqual(await SessionIndex.list(roots: [root], includeEmpty: true).count, 2)
        expectTrue(unrelated.isEmpty); expectEqual(try Data(contentsOf: file), before)
        // The header cache must notice a rewritten file (new title and size).
        try (fixture + "{\"type\":\"title_change\",\"title\":\"缓存更新\"}\n").write(to: file, atomically: true, encoding: .utf8)
        let refreshed = await SessionIndex.list(roots: [root])
        expectEqual(refreshed.first?.title, "缓存更新")
    }

    func testTailPreviewAndFastJSON() async throws {
        let sample: JSON = .object([
            "boolT": .bool(true), "boolF": .bool(false), "num": .number(42.5),
            "str": .string("中文∇α🙂"), "nil": .null,
            "arr": .array([.number(1), .bool(true), .string("ok")])
        ])
        let encoded = try sample.encoded()
        let decoded = try JSON.decodeFast(encoded)
        expectEqual(decoded, sample)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("tail.jsonl")
        var lines = ["{\"type\":\"session\",\"id\":\"s1\",\"cwd\":\"/tmp/p\"}"]
        for i in 0..<10 {
            lines.append("{\"type\":\"message\",\"message\":{\"role\":\"user\",\"content\":\"msg-\(i)\"}}")
        }
        lines.append("{\"type\":\"message\",\"message\":{\"role\":\"custom\",\"content\":\"secret\",\"display\":false}}")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        let preview = await SessionIndex.readTailPreview(path: file.path, maxBytes: 65_536, maxMessages: 4)
        expectTrue(preview != nil)
        expectEqual(preview?.messages.count, 4)
        expectEqual(preview?.hasOlder, true)
        expectEqual(TranscriptStore.plainText(preview!.messages.first!.message), "msg-6")
        expectEqual(TranscriptStore.plainText(preview!.messages.last!.message), "msg-9")
    }

    @MainActor func testProcessRoundTripAndGracefulShutdown() async throws {
        let source = Bundle.module.url(forResource: "omp-rpc", withExtension: "py", subdirectory: "Fixtures")!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("omp")
        try FileManager.default.copyItem(at: source, to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let client = RPCClient()
        var settled = false
        var received: [JSON] = []
        client.onEvent = { event in received.append(event); if event["type"].text == "session_settled" { settled = true } }
        try await client.start(executable: executable.path, cwd: directory.path, environment: ProcessInfo.processInfo.environment)
        let state = try await client.request("get_state")
        expectEqual(state["sessionId"].text, "fixture-session")
        _ = try await client.request("prompt", ["message": .string("fixture input")])
        for _ in 0..<100 { if settled { break }; try await Task.sleep(for: .milliseconds(10)) }
        expectTrue(settled)
        expectEqual(received.filter { $0["type"].text == "message_end" }.count, 1)
        do { _ = try await client.request("failure"); fail("Expected refusal") }
        catch let error as OmpError { expectEqual(error.code, "session_busy") }
        do { _ = try await client.request("hang", timeout: 0.05); fail("Expected timeout") } catch {}
        let nextDirectory = directory.appendingPathComponent("next")
        try FileManager.default.createDirectory(at: nextDirectory, withIntermediateDirectories: true)
        try await client.start(executable: executable.path, cwd: nextDirectory.path, environment: ProcessInfo.processInfo.environment, replacing: true)
        let replaced = try await client.request("get_state")
        expectEqual(replaced["sessionId"].text, "fixture-session")
        expectTrue(client.running)
        let stopped = await client.stop(); expectTrue(stopped); expectFalse(client.running)
    }
}

private func expectEqual<T: Equatable>(_ lhs: T, _ rhs: T, file: StaticString = #file, line: UInt = #line) {
    precondition(lhs == rhs, "Expected equality: \(lhs) != \(rhs)", file: file, line: line)
}
private func expectTrue(_ value: Bool, file: StaticString = #file, line: UInt = #line) { precondition(value, file: file, line: line) }
private func expectFalse(_ value: Bool, file: StaticString = #file, line: UInt = #line) { precondition(!value, file: file, line: line) }
private func expectThrows<T>(_ expression: @autoclosure () throws -> T, file: StaticString = #file, line: UInt = #line) {
    do { _ = try expression(); preconditionFailure("Expected an error", file: file, line: line) } catch {}
}
private func fail(_ message: String, file: StaticString = #file, line: UInt = #line) -> Never { preconditionFailure(message, file: file, line: line) }

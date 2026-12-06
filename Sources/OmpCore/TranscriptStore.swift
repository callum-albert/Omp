import Foundation

public struct TranscriptMessage: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var message: JSON
    public var streaming: Bool
    public init(id: String, message: JSON, streaming: Bool) {
        self.id = id; self.message = message; self.streaming = streaming
    }
}

public struct TranscriptStore: Sendable {
    public private(set) var messages: [TranscriptMessage] = []
    public private(set) var tools: [String: JSON] = [:]
    /// Tool ids touched by the most recent `consume` call. The reader uses this
    /// to patch only what changed instead of deep-comparing every tool result.
    public private(set) var changedTools: [String] = []
    /// Ids removed by the most recent `consume`/`removePending` call, so the
    /// reader never has to diff the whole transcript on every token.
    public private(set) var removedIDs: [String] = []
    private var activeAssistant: String?
    private var indexByID: [String: Int] = [:]
    public init() {}

    /// Omp marks context-only messages (for example host system reminders) with
    /// `display: false`. Its terminal transcript hides them; the desktop must
    /// do the same instead of rendering internal prompts as chat messages.
    public static func isHidden(_ message: JSON) -> Bool {
        if case .bool(false) = message["display"] { return true }
        return false
    }

    private mutating func rebuildIndex() {
        indexByID.removeAll(keepingCapacity: true)
        for (index, message) in messages.enumerated() { indexByID[message.id] = index }
    }

    public mutating func reset(history: [JSON] = []) {
        messages = history.filter { !Self.isHidden($0) }.enumerated().map { .init(id: "history-\($0.offset)", message: $0.element, streaming: false) }
        tools = [:]; activeAssistant = nil; changedTools = []; removedIDs = []
        rebuildIndex()
    }

    public mutating func addPending(_ text: String) -> String {
        let id = "pending-" + UUID().uuidString
        messages.append(.init(id: id, message: .object(["role": .string("user"), "content": .string(text)]), streaming: false))
        indexByID[id] = messages.count - 1
        return id
    }

    public mutating func removePending(_ id: String) {
        guard let index = indexByID[id] else { return }
        messages.remove(at: index)
        removedIDs = [id]
        rebuildIndex()
    }

    @discardableResult
    public mutating func consume(_ event: JSON) -> [String] {
        changedTools = []; removedIDs = []
        let type = event["type"].text
        if ["message_start", "message_update", "message_end"].contains(type) {
            let message = event["message"]
            guard !message["role"].text.isEmpty else { return [] }
            let role = message["role"].text
            let id = event["messageId"].string ?? ((type != "message_start" && role == "assistant" ? activeAssistant : nil) ?? UUID().uuidString)
            if Self.isHidden(message) {
                if let index = indexByID[id] {
                    messages.remove(at: index)
                    removedIDs = [id]
                    rebuildIndex()
                }
                if role == "assistant", type == "message_end" { activeAssistant = nil }
                return []
            }
            if role == "assistant" { activeAssistant = type == "message_end" ? nil : id }
            if let index = indexByID[id] {
                messages[index].message = message; messages[index].streaming = role == "assistant" && type != "message_end"
            } else if role == "user", let index = messages.firstIndex(where: { $0.id.hasPrefix("pending-") && Self.plainText($0.message) == Self.plainText(message) }) {
                let pendingID = messages[index].id
                indexByID.removeValue(forKey: pendingID)
                if pendingID != id { removedIDs.append(pendingID) }
                messages[index] = .init(id: id, message: message, streaming: false)
                indexByID[id] = index
            } else {
                indexByID[id] = messages.count
                messages.append(.init(id: id, message: message, streaming: role == "assistant" && type != "message_end"))
            }
            return [id]
        }
        if type.hasPrefix("tool_execution_") || type == "tool_stream_update", let id = event["toolCallId"].string {
            var record = tools[id]?.object ?? [:]
            record["name"] = event["toolName"].string.map(JSON.string) ?? record["name"] ?? .string("tool")
            if event["args"] != .null { record["args"] = event["args"] }
            record["running"] = .bool(type != "tool_execution_end")
            if type == "tool_execution_end" { record["result"] = event["result"]; record["isError"] = event["isError"] }
            else if event["partialResult"] != .null { record["result"] = event["partialResult"] }
            tools[id] = .object(record)
            changedTools = [id]
        }
        return []
    }

    public static func plainText(_ message: JSON) -> String {
        if let text = message["content"].string { return text }
        return message["content"].array.compactMap { $0["text"].string }.joined(separator: "\n")
    }
}

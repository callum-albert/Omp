import Foundation
import OmpCore

struct BtwMessage: Identifiable, Equatable {
    let id: String
    let role: String
    var text: String
    var error: String?
    var running: Bool
    var model: String? = nil
    var startedAt: Date? = nil
    var finishedAt: Date? = nil
    var recordID: String? = nil
    var followUp: Bool = false
}

struct DesktopPreferences: Codable, Equatable {
    var executable = ""
    var profile = ""
    var inheritShell = true
    var historyRoot = ""
    var fontSize = 16.0
    var appearance = "system"
    var limitReaderWidth = false
    var readerWidth = 2400.0
    var readerPadding = 8.0
    var hideProgressMessages = true
    init() {}
    enum CodingKeys: String, CodingKey {
        case executable, profile, inheritShell, historyRoot, fontSize, appearance, readerWidth, readerPadding, limitReaderWidth, hideProgressMessages
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        executable = try c.decodeIfPresent(String.self, forKey: .executable) ?? ""
        profile = try c.decodeIfPresent(String.self, forKey: .profile) ?? ""
        inheritShell = try c.decodeIfPresent(Bool.self, forKey: .inheritShell) ?? true
        historyRoot = try c.decodeIfPresent(String.self, forKey: .historyRoot) ?? ""
        fontSize = min(24, max(12, try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 16))
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? "system"
        limitReaderWidth = try c.decodeIfPresent(Bool.self, forKey: .limitReaderWidth) ?? false
        readerWidth = min(3200, max(600, try c.decodeIfPresent(Double.self, forKey: .readerWidth) ?? 2400))
        readerPadding = min(120, max(0, try c.decodeIfPresent(Double.self, forKey: .readerPadding) ?? 8))
        hideProgressMessages = try c.decodeIfPresent(Bool.self, forKey: .hideProgressMessages) ?? true
    }
    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "desktop.preferences"),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "desktop.preferences")
        }
    }
}

struct UserDialog: Identifiable {
    let id: String
    let request: JSON
}

struct Attachment: Identifiable {
    let id = UUID()
    let url: URL
    let image: JSON?
}

struct SessionUIState {
    var draft = ""
    var attachments: [Attachment] = []
    var notice: String?
    var noticeURL: URL?
    var lastError: String?
}

/// `/btw` streams independently of the main task.
@MainActor
final class BtwStore: ObservableObject {
    @Published var records: [JSON] = []
    @Published var messages: [BtwMessage] = []
}

/// Composer text changes on every keystroke; isolating it prevents redrawing
/// the transcript, sidebars, or window chrome while typing.
@MainActor
final class ComposerModel: ObservableObject {
    @Published var draft = ""
    @Published var commandIndex = 0
    @Published var dismissedQuery: String?
}

/// Sidebar-specific observable state. Streaming tokens, composer keystrokes,
/// model/thinking state, and inspector updates never invalidate the sidebar.
@MainActor
final class SidebarStore: ObservableObject {
    @Published var project: String = UserDefaults.standard.string(forKey: "desktop.project") ?? ""
    @Published var sessions: [SavedSession] = []
    @Published var emptySessions: [SavedSession] = []
    @Published var sessionsLoaded = false
    @Published var pinned = Set(UserDefaults.standard.stringArray(forKey: "desktop.pinned") ?? [])
    @Published var archived = Set(UserDefaults.standard.stringArray(forKey: "desktop.archived") ?? [])
    @Published var archivedProjects = Set(UserDefaults.standard.stringArray(forKey: "desktop.archivedProjects") ?? [])
    @Published var hiddenProjects = Set(UserDefaults.standard.stringArray(forKey: "desktop.hiddenProjects") ?? [])
    @Published var activeSessionID = ""
    @Published var pendingSessionID: String?
    @Published var runtimeBusy: [String: Bool] = [:]
    @Published var runtimePendingUI: [String: Int] = [:]
    @Published var runtimeAlerts: [String: Bool] = [:]
    @Published var persistedAlerts: Set<String> = []

    init() {
        // Hydrate persisted alert keys once at startup so row rendering never hits UserDefaults.
        let prefix = "desktop.alert."
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix(prefix) {
            if value is String {
                persistedAlerts.insert(String(key.dropFirst(prefix.count)))
            }
        }
    }

    var workspaces: [String] {
        var seen = Set<String>(), paths: [String] = []
        for session in sessions where !archived.contains(session.id) {
            if !seen.contains(session.cwd) { seen.insert(session.cwd); paths.append(session.cwd) }
        }
        if !project.isEmpty, !seen.contains(project) { paths.append(project) }
        return paths.filter { !archivedProjects.contains($0) && (!hiddenProjects.contains($0) || $0 == project) }
    }

    func togglePin(_ id: String) {
        if !pinned.insert(id).inserted { pinned.remove(id) }
        UserDefaults.standard.set(Array(pinned), forKey: "desktop.pinned")
    }
    func toggleArchive(_ id: String) {
        if !archived.insert(id).inserted { archived.remove(id) }
        UserDefaults.standard.set(Array(archived), forKey: "desktop.archived")
    }
    func archiveWorkspace(_ path: String) {
        archivedProjects.insert(path)
        UserDefaults.standard.set(Array(archivedProjects), forKey: "desktop.archivedProjects")
    }
    func unarchiveWorkspace(_ path: String) {
        archivedProjects.remove(path)
        UserDefaults.standard.set(Array(archivedProjects), forKey: "desktop.archivedProjects")
    }
    func hideWorkspace(_ path: String) {
        hiddenProjects.insert(path)
        UserDefaults.standard.set(Array(hiddenProjects), forKey: "desktop.hiddenProjects")
    }
    func unhideWorkspace(_ path: String) {
        hiddenProjects.remove(path)
        UserDefaults.standard.set(Array(hiddenProjects), forKey: "desktop.hiddenProjects")
    }

    func setPersistedAlert(_ message: String, for id: String) {
        guard !id.isEmpty else { return }
        UserDefaults.standard.set(message, forKey: "desktop.alert." + id)
        persistedAlerts.insert(id)
    }

    func consumePersistedAlert(for id: String) -> String? {
        guard !id.isEmpty else { return nil }
        let key = "desktop.alert." + id
        let value = UserDefaults.standard.string(forKey: key)
        if value != nil { UserDefaults.standard.removeObject(forKey: key) }
        persistedAlerts.remove(id)
        return value
    }

    func clearPersistedAlert(for id: String) {
        guard !id.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: "desktop.alert." + id)
        persistedAlerts.remove(id)
    }
}

/// Bounded LRU memory cache for recently visited transcripts with both count and byte budgets.
struct TranscriptCache {
    struct Entry {
        var messages: [TranscriptMessage]
        var runs: [String: JSON]
        var estimatedBytes: Int
    }
    private var storage: [String: Entry] = [:]
    private var order: [String] = []
    private var totalBytes = 0
    let maxEntries: Int
    let maxBytes: Int

    init(maxEntries: Int = 24, maxBytes: Int = 20 * 1024 * 1024) {
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    mutating func get(_ id: String) -> Entry? {
        guard let entry = storage[id] else { return nil }
        if order.last != id {
            order.removeAll { $0 == id }
            order.append(id)
        }
        return entry
    }

    mutating func set(_ id: String, messages: [TranscriptMessage], runs: [String: JSON]) {
        guard !id.isEmpty, !messages.isEmpty else { return }
        let normalized = messages.enumerated().map { index, msg in
            TranscriptMessage(id: "history-\(index)", message: msg.message, streaming: msg.streaming)
        }
        let cost = Self.estimateBytes(normalized)
        // Never let a single giant image-heavy transcript evict the whole cache.
        guard cost <= maxBytes / 2 else { return }
        if let old = storage.removeValue(forKey: id) {
            totalBytes -= old.estimatedBytes
            order.removeAll { $0 == id }
        }
        storage[id] = Entry(messages: normalized, runs: runs, estimatedBytes: cost)
        order.append(id)
        totalBytes += cost
        while order.count > maxEntries || totalBytes > maxBytes {
            let evicted = order.removeFirst()
            if let removed = storage.removeValue(forKey: evicted) {
                totalBytes -= removed.estimatedBytes
            }
        }
    }

    mutating func remove(_ id: String) {
        if let removed = storage.removeValue(forKey: id) {
            totalBytes -= removed.estimatedBytes
            order.removeAll { $0 == id }
        }
    }

    private static func estimateBytes(_ messages: [TranscriptMessage]) -> Int {
        var total = 0
        for item in messages {
            total += 128 + estimateJSON(item.message)
        }
        return total
    }

    private static func estimateJSON(_ value: JSON) -> Int {
        switch value {
        case .string(let s): return s.utf8.count
        case .array(let arr): return arr.reduce(16) { $0 + estimateJSON($1) }
        case .object(let dict): return dict.reduce(32) { $0 + $1.key.utf8.count + estimateJSON($1.value) }
        case .number, .bool, .null: return 8
        }
    }
}

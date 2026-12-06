import Foundation

public struct SavedSession: Identifiable, Sendable, Equatable {
    public let id: String
    public let path: String
    public let cwd: String
    public let title: String
    public let modified: Date
    public let hasMessages: Bool
}

/// Header parsing is the expensive part of listing (up to 128 KiB per file).
/// Sessions only change when their file's modification date or size changes,
/// so a bounded cache keeps a periodic refresh proportional to the sessions
/// that actually moved instead of the whole history.
private final class SessionHeaderCache: @unchecked Sendable {
    private struct Entry { let modified: Date; let size: Int; let value: SavedSession }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func value(for url: URL, modified: Date, size: Int, load: () -> SavedSession?) -> SavedSession? {
        let key = url.path
        lock.lock(); let hit = entries[key]; lock.unlock()
        if let hit, hit.modified == modified, hit.size == size { return hit.value }
        guard let value = load() else { return nil }
        lock.lock()
        if entries.count > 4096 { entries.removeAll(keepingCapacity: true) }
        entries[key] = Entry(modified: modified, size: size, value: value)
        lock.unlock()
        return value
    }
}

public struct SessionTailPreview: Sendable {
    public let messages: [TranscriptMessage]
    public let hasOlder: Bool
    public init(messages: [TranscriptMessage], hasOlder: Bool) {
        self.messages = messages; self.hasOlder = hasOlder
    }
}

public enum SessionIndex {
    private static let headerCache = SessionHeaderCache()

    /// Read-only metadata discovery. Restore/write operations always go through Omp RPC.
    ///
    /// Omp's own resume picker hides session files that never received a message, so the
    /// desktop list must hide them too; otherwise every launch or aborted connect leaves an
    /// "未命名会话" behind that the CLI never shows.
    public static func list(roots: [URL], cwd: String? = nil, includeEmpty: Bool = false) async -> [SavedSession] {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let project = cwd.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }
            var found: [String: SavedSession] = [:]
            for root in Set(roots.map(\.standardizedFileURL)) {
                let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                var files = children.filter { $0.pathExtension == "jsonl" }
                for child in children where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    files += ((try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                        .filter { $0.pathExtension == "jsonl" }
                }
                for file in files {
                    let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                    let modified = attrs?.contentModificationDate ?? .distantPast
                    let size = attrs?.fileSize ?? -1
                    guard let info = Self.headerCache.value(for: file, modified: modified, size: size, load: { read(file) }) else { continue }
                    if !includeEmpty, !info.hasMessages { continue }
                    if let project, URL(fileURLWithPath: info.cwd).standardizedFileURL.resolvingSymlinksInPath().path != project { continue }
                    if found[info.id].map({ $0.modified < info.modified }) ?? true { found[info.id] = info }
                }
            }
            return found.values.sorted { $0.modified > $1.modified }
        }.value
    }

    public static func read(_ file: URL) -> SavedSession? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 131_072) else { return nil }
        // A recent Omp file starts with a fixed-width title slot, followed by the session header.
        let lines = head.split(separator: 10)
        var header: JSON?, title = "", firstPrompt = "", hasMessages = false
        for line in lines.prefix(200) {
            guard let entry = try? JSON.decodeFast(Data(line)) else { continue }
            let type = entry["type"].text
            if type == "message" { hasMessages = true }
            switch type {
            case "title": title = entry["title"].text
            case "session": header = entry; if title.isEmpty { title = entry["title"].text }
            case "title_change": title = entry["title"].text
            case "message" where firstPrompt.isEmpty && entry["message"]["role"].text == "user":
                firstPrompt = TranscriptStore.plainText(entry["message"])
            default: break
            }
        }
        guard let header, let id = header["id"].string, !header["cwd"].text.isEmpty else { return nil }
        let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        let display = (title.isEmpty ? firstPrompt : title).components(separatedBy: .newlines).joined(separator: " ")
        return SavedSession(id: id, path: file.path, cwd: header["cwd"].text,
                            title: display.isEmpty ? "未命名会话" : String(display.prefix(140)),
                            modified: attrs?.contentModificationDate ?? .distantPast,
                            hasMessages: hasMessages)
    }

    /// Bounded read-only tail snapshot of a session JSONL for instant first-switch preview.
    /// Never mutates the file; Omp RPC remains the authoritative source of truth and reconciles
    /// the transcript as soon as `switch_session` + `get_messages_page` completes.
    public static func readTailPreview(path: String, maxBytes: Int = 524_288, maxMessages: Int = 40) async -> SessionTailPreview? {
        await Task.detached(priority: .userInitiated) {
            let url = URL(fileURLWithPath: path)
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let fileSize = try? handle.seekToEnd(), fileSize > 0 else { return nil }
            let seeked = fileSize > UInt64(maxBytes)
            let startOffset = seeked ? fileSize - UInt64(maxBytes) : 0
            try? handle.seek(toOffset: startOffset)
            guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }

            var lines = data.split(separator: 10, omittingEmptySubsequences: true)
            if seeked, !lines.isEmpty { lines.removeFirst() }

            var rawMessages: [JSON] = []
            rawMessages.reserveCapacity(min(lines.count, maxMessages * 2))
            for line in lines {
                guard let entry = try? JSON.decodeFast(Data(line)) else { continue }
                let type = entry["type"].text
                if type == "message" {
                    let msg = entry["message"]
                    if !msg["role"].text.isEmpty, !TranscriptStore.isHidden(msg) {
                        rawMessages.append(msg)
                    }
                } else if type == "compaction" || type == "clear" {
                    // A reset/compaction boundary supersedes earlier messages in the preview.
                    rawMessages.removeAll(keepingCapacity: true)
                }
            }
            guard !rawMessages.isEmpty else { return nil }
            let hasOlder = seeked || rawMessages.count > maxMessages
            let slice = rawMessages.count > maxMessages ? Array(rawMessages.suffix(maxMessages)) : rawMessages
            let messages = slice.enumerated().map { idx, msg in
                TranscriptMessage(id: "preview-\(idx)", message: msg, streaming: false)
            }
            return SessionTailPreview(messages: messages, hasOlder: hasOlder)
        }.value
    }
}

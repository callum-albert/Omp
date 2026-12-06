import AppKit
import Foundation
import OmpCore

@MainActor
final class SessionRuntime {
    let client: RPCClient
    var id: String
    var file: String
    var project: String
    var isBusy: Bool
    var name: String
    var approvalMode = ""
    var pendingUI: [JSON] = []
    var draft = ""
    var attachments: [Attachment] = []
    var extensionStatuses: [String: String] = [:]
    var extensionWidgets: [String: [String]] = [:]
    var notice: String?
    var noticeURL: URL?
    var lastError: String?
    var idleSince: Date?
    var intentionalStop = false
    /// An empty, already-running Omp process kept warm for a workspace so
    /// cross-workspace switching only needs `switch_session` instead of cold launch.
    var warmWorkspace = false

    init(client: RPCClient, id: String, file: String, project: String, isBusy: Bool, name: String) {
        self.client = client
        self.id = id
        self.file = file
        self.project = project
        self.isBusy = isBusy
        self.name = name
    }
}

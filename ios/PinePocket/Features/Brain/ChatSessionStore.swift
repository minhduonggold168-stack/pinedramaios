import Foundation

enum ChatAttachmentKind: String, Codable, Equatable {
    case video
    case file
    case webPage
}

struct ChatAttachment: Identifiable, Codable, Equatable {
    let id: UUID
    let kind: ChatAttachmentKind
    let title: String
    let urlString: String?
    let filePath: String?
    let contentPreview: String?

    init(
        id: UUID = UUID(),
        kind: ChatAttachmentKind,
        title: String,
        urlString: String? = nil,
        filePath: String? = nil,
        contentPreview: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.urlString = urlString
        self.filePath = filePath
        self.contentPreview = contentPreview
    }
}

enum TaskJobStatus: String, Codable, Equatable {
    case queued
    case running
    case completed
    case failed
    case needsPC = "needs_pc"
}

struct TaskJobProgress: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var jobType: String // video_edit_job | 3d_scene_job | web_action
    var status: TaskJobStatus
    var progress: Double // 0.0 ... 1.0
    var recipeJSON: String
    var target: String // local | pinedesk_pc
    var outputPath: String?
    var note: String?
    var updatedAt: Date

    var percentInt: Int {
        Int(max(0, min(100, (progress * 100.0).rounded())))
    }

    var outputURL: URL? {
        guard let outputPath, !outputPath.isEmpty else { return nil }
        return URL(fileURLWithPath: outputPath)
    }
}

struct StoredChatMessage: Identifiable, Codable, Equatable {
    let id: UUID
    let role: String // user | assistant | system_note
    var text: String
    var jsonPayload: String?
    var validationStatus: String?
    var attachments: [ChatAttachment]
    var job: TaskJobProgress?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        role: String,
        text: String,
        jsonPayload: String? = nil,
        validationStatus: String? = nil,
        attachments: [ChatAttachment] = [],
        job: TaskJobProgress? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.jsonPayload = jsonPayload
        self.validationStatus = validationStatus
        self.attachments = attachments
        self.job = job
        self.createdAt = createdAt
    }
}

struct ChatFolder: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var icon: String

    init(id: UUID = UUID(), name: String, icon: String = "folder") {
        self.id = id
        self.name = name
        self.icon = icon
    }

    static func defaults() -> [ChatFolder] {
        [
            ChatFolder(id: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-000000000001") ?? UUID(), name: "Công việc", icon: "briefcase"),
            ChatFolder(id: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-000000000002") ?? UUID(), name: "Video & 3D", icon: "film"),
            ChatFolder(id: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-000000000003") ?? UUID(), name: "Ghi chú", icon: "note.text")
        ]
    }
}

struct ChatSession: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var folderID: UUID?
    var updatedAt: Date
    var messages: [StoredChatMessage]

    init(
        id: UUID = UUID(),
        title: String = "Cuộc trò chuyện mới",
        folderID: UUID? = nil,
        updatedAt: Date = Date(),
        messages: [StoredChatMessage] = []
    ) {
        self.id = id
        self.title = title
        self.folderID = folderID
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

/// Persists multi-session chat history and folders asynchronously under `SandboxStorage.shared.chatsRoot`
/// (automatically excluded from iCloud backup).
@MainActor
final class ChatSessionStore: ObservableObject {
    private static let storeFilename = "pinering_sessions_v3.json"

    private struct PersistedPayload: Codable {
        var folders: [ChatFolder]
        var sessions: [ChatSession]
        var activeSessionID: UUID?
    }

    @Published var folders: [ChatFolder] = ChatFolder.defaults()
    @Published var sessions: [ChatSession] = []
    @Published var activeSessionID: UUID?
    @Published var selectedFolderID: UUID?
    @Published var searchQuery: String = ""

    init() {
        let initial = ChatSession()
        sessions = [initial]
        activeSessionID = initial.id
        Task { [weak self] in
            await self?.loadAsync()
        }
    }

    var activeSession: ChatSession? {
        guard let activeSessionID else { return sessions.first }
        return sessions.first(where: { $0.id == activeSessionID }) ?? sessions.first
    }

    var filteredSessions: [ChatSession] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sessions
            .filter { session in
                if let folderID = selectedFolderID, session.folderID != folderID {
                    return false
                }
                if query.isEmpty { return true }
                if session.title.lowercased().contains(query) { return true }
                return session.messages.contains { $0.text.lowercased().contains(query) }
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    func createNewSession(folderID: UUID? = nil) -> ChatSession {
        let session = ChatSession(folderID: folderID ?? selectedFolderID)
        sessions.insert(session, at: 0)
        activeSessionID = session.id
        persistAsync()
        return session
    }

    func selectSession(_ id: UUID) {
        activeSessionID = id
    }

    func deleteSession(_ id: UUID) {
        sessions.removeAll { $0.id == id }
        if activeSessionID == id {
            if let first = sessions.first {
                activeSessionID = first.id
            } else {
                createNewSession()
                return
            }
        }
        persistAsync()
    }

    func createFolder(name: String, icon: String = "folder") {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        folders.append(ChatFolder(name: trimmed, icon: icon))
        persistAsync()
    }

    func syncMessages(_ messages: [BrainMessage], titleHint: String? = nil) {
        let mapped = messages.map { msg in
            StoredChatMessage(
                id: msg.id,
                role: msg.role,
                text: msg.text,
                jsonPayload: msg.jsonPayload,
                validationStatus: msg.validationStatus,
                attachments: msg.attachments,
                job: msg.job
            )
        }
        guard let targetID = activeSessionID,
              let idx = sessions.firstIndex(where: { $0.id == targetID }) else {
            let newSession = ChatSession(
                title: deriveTitle(from: mapped, hint: titleHint),
                folderID: selectedFolderID,
                updatedAt: Date(),
                messages: mapped
            )
            sessions.insert(newSession, at: 0)
            activeSessionID = newSession.id
            persistAsync()
            return
        }
        sessions[idx].messages = mapped
        sessions[idx].updatedAt = Date()
        if sessions[idx].title == "Cuộc trò chuyện mới" || sessions[idx].title.isEmpty {
            sessions[idx].title = deriveTitle(from: mapped, hint: titleHint)
        }
        persistAsync()
    }

    func currentBrainMessages() -> [BrainMessage] {
        guard let session = activeSession else { return [] }
        return session.messages.map { stored in
            BrainMessage(
                id: stored.id,
                role: stored.role,
                text: stored.text,
                jsonPayload: stored.jsonPayload,
                validationStatus: stored.validationStatus,
                attachments: stored.attachments,
                job: stored.job
            )
        }
    }

    private func deriveTitle(from messages: [StoredChatMessage], hint: String?) -> String {
        if let hint, !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(hint.trimmingCharacters(in: .whitespacesAndNewlines).prefix(42))
        }
        if let firstUser = messages.first(where: { $0.role == "user" })?.text {
            let clean = firstUser.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                return String(clean.prefix(42))
            }
        }
        return "Cuộc trò chuyện mới"
    }

    private func loadAsync() async {
        let url = SandboxStorage.shared.chatsRoot.appendingPathComponent(Self.storeFilename)
        let payload = await Task.detached(priority: .utility) { () -> PersistedPayload? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(PersistedPayload.self, from: data)
        }.value
        guard let payload else { return }
        if !payload.folders.isEmpty {
            folders = payload.folders
        }
        if !payload.sessions.isEmpty {
            sessions = payload.sessions
            activeSessionID = payload.activeSessionID ?? payload.sessions.first?.id
        }
    }

    private func persistAsync() {
        let payload = PersistedPayload(
            folders: folders,
            sessions: sessions,
            activeSessionID: activeSessionID
        )
        let url = SandboxStorage.shared.chatsRoot.appendingPathComponent(Self.storeFilename)
        Task.detached(priority: .utility) {
            let dir = SandboxStorage.shared.chatsRoot
            if !FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                SandboxStorage.shared.markExcludedFromBackup(dir)
            }
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: .atomic)
                SandboxStorage.shared.markExcludedFromBackup(url)
            }
        }
    }
}

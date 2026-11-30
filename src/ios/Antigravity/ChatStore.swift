//
//  ChatStore.swift
//  Antigravity for iOS — Local JSON store for sessions, folders, transcripts, and search
//

import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif

private final class AsyncJSONWriter<Value: Encodable & Sendable>: @unchecked Sendable {
    private let url: URL
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: Value?
    private var scheduled = false
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    init(url: URL, queue: DispatchQueue) {
        self.url = url
        self.queue = queue
    }

    func write(_ value: Value) {
        lock.lock()
        pending = value
        let shouldSchedule = !scheduled
        if shouldSchedule { scheduled = true }
        lock.unlock()

        guard shouldSchedule else { return }
        queue.async {
            self.lock.lock()
            let latest = self.pending
            self.pending = nil
            self.scheduled = false
            self.lock.unlock()
            if let latest, let data = try? self.encoder.encode(latest) {
                try? data.write(to: self.url, options: .atomic)
            }
        }
    }
}

@MainActor
final class ChatStore: ObservableObject {
    static let shared = ChatStore()
    private let logger = AppLogger(category: "ChatStore")

    @Published private(set) var sessions: [ChatSession] = []
    @Published private(set) var folders: [ChatFolder] = []
    @Published var activeSessionIds: Set<String> = []
    @Published var pendingApprovalSessionIds: Set<String> = []

    let transcriptChanges = PassthroughSubject<Void, Never>()
    private let conversationSearch = ConversationSearch()
    private var transcriptRevisions: [String: UInt64] = [:]

    private let baseDir: URL
    private let sessionsURL: URL
    private let foldersURL: URL
    private let transcriptFiles: TranscriptFiles
    private let metadataQueue = DispatchQueue(label: "io.github.jayvoidba.antigravity.metadata", qos: .utility)
    private let sessionsWriter: AsyncJSONWriter<[ChatSession]>
    private let foldersWriter: AsyncJSONWriter<[ChatFolder]>

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        baseDir = appSupport.appendingPathComponent("AntigravityStore", isDirectory: true)
        sessionsURL = baseDir.appendingPathComponent("sessions.json")
        foldersURL = baseDir.appendingPathComponent("folders.json")
        let transcriptsDir = baseDir.appendingPathComponent("transcripts", isDirectory: true)
        transcriptFiles = TranscriptFiles(directory: transcriptsDir)
        sessionsWriter = AsyncJSONWriter(url: sessionsURL, queue: metadataQueue)
        foldersWriter = AsyncJSONWriter(url: foldersURL, queue: metadataQueue)
        try? FileManager.default.createDirectory(at: transcriptsDir, withIntermediateDirectories: true)
        loadAll()
    }

    func loadAll() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: sessionsURL),
           let decoded = try? decoder.decode([ChatSession].self, from: data) {
            sessions = decoded.sorted { $0.updatedAt > $1.updatedAt }
        }
        if let data = try? Data(contentsOf: foldersURL),
           let decoded = try? decoder.decode([ChatFolder].self, from: data) {
            folders = decoded
        }
    }

    private func persistSessions() {
        sessionsWriter.write(sessions)
    }

    private func persistFolders() {
        foldersWriter.write(folders)
    }

    // MARK: - Sessions CRUD

    @discardableResult
    func createSession(workspacePath: String? = nil, folderId: String? = nil) -> ChatSession {
        let session = ChatSession(
            workspacePath: workspacePath ?? AppSettings.shared.defaultWorkspace,
            folderId: folderId
        )
        sessions.insert(session, at: 0)
        persistSessions()
        return session
    }

    func session(for id: String) -> ChatSession? {
        sessions.first { $0.id == id }
    }

    func updateSession(_ updated: ChatSession) {
        var copy = updated
        copy.updatedAt = Date()
        if let idx = sessions.firstIndex(where: { $0.id == copy.id }) {
            if idx == 0 {
                sessions[0] = copy
            } else {
                sessions.remove(at: idx)
                sessions.insert(copy, at: 0)
            }
        } else {
            sessions.insert(copy, at: 0)
        }
        persistSessions()
    }

    func togglePin(_ id: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].pinnedAt = sessions[idx].pinnedAt == nil ? Date() : nil
        persistSessions()
    }

    func renameSession(_ id: String, title: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sessions[idx].title = trimmed
        persistSessions()
        ChatViewModelStore.shared.syncSessionTitle(for: id, title: trimmed)
    }

    func moveSessions(_ ids: Set<String>, toFolder folderId: String?) {
        for idx in sessions.indices where ids.contains(sessions[idx].id) {
            sessions[idx].folderId = folderId
        }
        persistSessions()
    }

    func deleteSessions(_ ids: Set<String>) {
        for id in ids {
            ChatViewModelStore.shared.removeViewModel(for: id)
            activeSessionIds.remove(id)
            pendingApprovalSessionIds.remove(id)
            transcriptRevisions.removeValue(forKey: id)
        }
        transcriptFiles.remove(ids)
        sessions.removeAll { ids.contains($0.id) }
        persistSessions()
        Task { await conversationSearch.removeSessions(ids) }
    }

    // MARK: - Folders CRUD

    @discardableResult
    func createFolder(name: String, colorHex: String = "5856D6") -> ChatFolder {
        let folder = ChatFolder(name: name, colorHex: colorHex)
        folders.append(folder)
        persistFolders()
        return folder
    }

    func renameFolder(_ id: String, name: String) {
        guard let idx = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[idx].name = name
        persistFolders()
    }

    func deleteFolder(_ id: String, deleteSessionsToo: Bool = false) {
        if deleteSessionsToo {
            let memberIds = Set(sessions.filter { $0.folderId == id }.map(\.id))
            deleteSessions(memberIds)
        } else {
            for idx in sessions.indices where sessions[idx].folderId == id {
                sessions[idx].folderId = nil
            }
            persistSessions()
        }
        folders.removeAll { $0.id == id }
        persistFolders()
    }

    // MARK: - Transcripts

    func loadMessages(for sessionId: String) async -> [ChatMessage] {
        guard session(for: sessionId) != nil else { return [] }
        let messages = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [transcriptFiles] in
                continuation.resume(returning: transcriptFiles.loadMessages(for: sessionId))
            }
        }
        return session(for: sessionId) == nil ? [] : messages
    }

    func saveMessages(_ messages: [ChatMessage], for sessionId: String) {
        guard session(for: sessionId) != nil else { return }
        transcriptFiles.save(messages, for: sessionId) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session(for: sessionId) != nil else { return }
                switch result {
                case .success:
                    self.transcriptRevisions[sessionId, default: 0] &+= 1
                    self.transcriptChanges.send(())
                case .failure:
                    self.logger.error("Failed to save conversation history")
                }
            }
        }
        #if canImport(UIKit)
        // Streaming turns may checkpoint after the scene has already entered the background.
        if UIApplication.shared.applicationState == .background {
            flushTranscriptWrites()
        }
        #endif
    }

    func flushTranscriptWrites() {
        transcriptFiles.flush()
        metadataQueue.sync {}
    }

    func exportMarkdown(for sessionId: String) async -> String {
        guard let session = session(for: sessionId) else { return "" }
        let markdown = await transcriptFiles.exportMarkdown(for: session)
        return self.session(for: sessionId) == nil ? "" : markdown
    }

    func search(query: String) async -> [ConversationSearchHit] {
        await conversationSearch.search(
            query: query, sessions: sessions, directory: transcriptFiles.directory, revisions: transcriptRevisions
        )
    }
}

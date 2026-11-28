//
//  ChatStore.swift
//  Antigravity for iOS — Local JSON store for sessions, folders, transcripts, and search
//

import Foundation
import Combine

@MainActor
final class ChatStore: ObservableObject {
    static let shared = ChatStore()
    private let logger = AppLogger(category: "ChatStore")

    @Published private(set) var sessions: [ChatSession] = []
    @Published private(set) var folders: [ChatFolder] = []
    @Published var activeSessionIds: Set<String> = []
    @Published var pendingApprovalSessionIds: Set<String> = []

    private let baseDir: URL
    private let sessionsURL: URL
    private let foldersURL: URL
    private let transcriptsDir: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        baseDir = appSupport.appendingPathComponent("AntigravityStore", isDirectory: true)
        sessionsURL = baseDir.appendingPathComponent("sessions.json")
        foldersURL = baseDir.appendingPathComponent("folders.json")
        transcriptsDir = baseDir.appendingPathComponent("transcripts", isDirectory: true)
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
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(sessions) {
            try? data.write(to: sessionsURL, options: .atomic)
        }
    }

    private func persistFolders() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(folders) {
            try? data.write(to: foldersURL, options: .atomic)
        }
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
            sessions[idx] = copy
        } else {
            sessions.insert(copy, at: 0)
        }
        sessions.sort { $0.updatedAt > $1.updatedAt }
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
            try? FileManager.default.removeItem(at: transcriptURL(for: id))
        }
        sessions.removeAll { ids.contains($0.id) }
        persistSessions()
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

    private func transcriptURL(for sessionId: String) -> URL {
        transcriptsDir.appendingPathComponent("\(sessionId).json")
    }

    func loadMessages(for sessionId: String) -> [ChatMessage] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: transcriptURL(for: sessionId)),
              let transcript = try? decoder.decode(SessionTranscript.self, from: data) else {
            return []
        }
        return transcript.messages
    }

    func saveMessages(_ messages: [ChatMessage], for sessionId: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let transcript = SessionTranscript(sessionId: sessionId, messages: messages)
        if let data = try? encoder.encode(transcript) {
            try? data.write(to: transcriptURL(for: sessionId), options: .atomic)
        }
    }

    func exportMarkdown(for sessionId: String) -> String {
        guard let sess = session(for: sessionId) else { return "" }
        let msgs = loadMessages(for: sessionId)
        var lines: [String] = ["# \(sess.title)", "", "- Workspace: `\(sess.workspacePath)`", "- Model: `\(sess.modelId)`", ""]
        for m in msgs {
            if m.role == .user {
                lines.append("## User")
                lines.append(m.text)
            } else {
                lines.append("## Antigravity")
                for b in m.blocks {
                    switch b.kind {
                    case .thinking:
                        lines.append("<details><summary>Reasoning</summary>\n\n\(b.content)\n</details>")
                    case .text:
                        lines.append(b.content)
                    case .toolCall:
                        lines.append("> **Tool**: `\(b.toolTitle ?? b.toolName ?? "tool")` (\(b.toolStatus ?? ""))")
                        if let out = b.toolOutput, !out.isEmpty {
                            lines.append("```text\n\(out.prefix(2000))\n```")
                        }
                    case .info:
                        lines.append("> \(b.content)")
                    }
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    func search(query: String) -> [(session: ChatSession, snippet: String?)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return sessions.map { ($0, nil) } }
        var results: [(ChatSession, String?)] = []
        for s in sessions {
            if s.title.lowercased().contains(q) || s.lastMessagePreview.lowercased().contains(q) {
                results.append((s, nil))
                continue
            }
            let msgs = loadMessages(for: s.id)
            if let hit = msgs.first(where: {
                $0.text.lowercased().contains(q) || $0.blocks.contains(where: { $0.content.lowercased().contains(q) })
            }) {
                let text = hit.role == .user ? hit.text : hit.blocks.map(\.content).joined(separator: " ")
                let snippet = extractSnippet(from: text, query: q)
                results.append((s, snippet))
            }
        }
        return results
    }

    private func extractSnippet(from text: String, query: String) -> String {
        guard let range = text.lowercased().range(of: query) else {
            return String(text.prefix(100))
        }
        let start = text.index(range.lowerBound, offsetBy: -25, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 65, limitedBy: text.endIndex) ?? text.endIndex
        let prefix = start > text.startIndex ? "..." : ""
        let suffix = end < text.endIndex ? "..." : ""
        return prefix + String(text[start..<end]).replacingOccurrences(of: "\n", with: " ") + suffix
    }
}

//
//  ChatModels.swift
//  Antigravity for iOS — Persistent conversation, folder, block, and attachment models
//

import Foundation

struct ChatFolder: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var name: String
    var colorHex: String = "5856D6"
    var createdAt: Date = Date()
}

struct ChatAttachment: Identifiable, Codable, Equatable, Sendable {
    var id: String = UUID().uuidString
    var fileName: String
    var mimeType: String
    var localPath: String // Host path or linux path
    var isImage: Bool
}

enum AssistantBlockKind: String, Codable, Equatable, Sendable {
    case text
    case thinking
    case toolCall
    case info
}

struct ChatBlock: Identifiable, Codable, Equatable, Sendable {
    var id: String = UUID().uuidString
    var kind: AssistantBlockKind
    var content: String = ""
    // Tool call fields
    var toolCallId: String?
    var toolName: String?
    var toolTitle: String?
    var toolKind: String?
    var toolStatus: String? // in_progress, pending, completed, failed
    var toolArgs: String?
    var toolOutput: String?
    var diffPath: String?
    var diffOldText: String?
    var diffNewText: String?
    var startedAt: Date?
    var finishedAt: Date?

    var toolOutputPreview: String? {
        guard let toolOutput, !toolOutput.isEmpty else { return nil }
        let whitespace = CharacterSet.whitespacesAndNewlines
        let prefix = toolOutput.unicodeScalars.drop(while: { whitespace.contains($0) }).prefix(512)
        return String(prefix).trimmingCharacters(in: whitespace).replacingOccurrences(of: "\n", with: " ")
    }
}

enum ChatRole: String, Codable, Equatable, Sendable {
    case user
    case assistant
}

struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    var id: String = UUID().uuidString
    var role: ChatRole
    var text: String = ""
    var blocks: [ChatBlock] = []
    var attachments: [ChatAttachment] = []
    var timestamp: Date = Date()
    var usage: ACPUsage?
    var modelLabel: String?
}

struct ChatSession: Identifiable, Codable, Equatable, Sendable {
    var id: String = UUID().uuidString
    var acpSessionId: String?
    var title: String = "New Conversation"
    var lastMessagePreview: String = ""
    var workspacePath: String = "/root/workspace"
    var category: String = "code"
    var folderId: String?
    var pinnedAt: Date?
    var isArchived: Bool = false
    var modelId: String = "gemini-4-neon"
    var thoughtLevel: String = "high"
    var modeId: String = "default"
    var totalInputTokens: Int = 0
    var totalOutputTokens: Int = 0
    var totalThoughtTokens: Int = 0
    var planSteps: [ACPPlanStep]? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

struct SessionTranscript: Codable {
    var sessionId: String
    var messages: [ChatMessage]
}

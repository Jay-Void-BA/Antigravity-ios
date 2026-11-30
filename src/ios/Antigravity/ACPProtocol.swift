//
//  ACPProtocol.swift
//  Antigravity for iOS — Agent Client Protocol (ACP v1) JSON-RPC 2.0 wire types
//  Matches Google Antigravity CLI (`agy acp` 1.5.18+) protocol schema.
//

import Foundation

/// JSON-RPC 2.0 ID supporting both integer and string IDs (`agy acp` uses string IDs on server requests).
enum JSONRPCID: Codable, Hashable, CustomStringConvertible {
    case int(Int)
    case string(String)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) {
            self = .int(i)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else {
            throw DecodingError.typeMismatch(JSONRPCID.self, .init(codingPath: decoder.codingPath, debugDescription: "Expected Int or String"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .int(let i): try c.encode(i)
        case .string(let s): try c.encode(s)
        }
    }

    var description: String {
        switch self {
        case .int(let i): return "\(i)"
        case .string(let s): return s
        }
    }

    var wireValue: Any {
        switch self {
        case .int(let i): return i
        case .string(let s): return s
        }
    }
}

/// Arbitrary JSON value for flexible ACP payloads (tool arguments, outputs, metadata).
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let i): return Int(exactly: i)
        case .double(let d): return Int(exactly: d.rounded(.towardZero))
        default: return nil
        }
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    func prettyString() -> String {
        switch self {
        case .string(let s): return s
        default:
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(self), let str = String(data: data, encoding: .utf8) {
                return str
            }
            return ""
        }
    }
}

enum JSONProcessOutput {
    static func decodeObject(from bytes: Data, using decoder: JSONDecoder) -> [String: JSONValue]? {
        if bytes.first == 0x7B,
           bytes.withUnsafeBytes({ buffer in
               agy_valid_utf8(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
           }),
           let object = try? decoder.decode([String: JSONValue].self, from: bytes) {
            return object
        }
        // Keep accepting padding and the pipe's historical Latin-1 fallback.
        let trimmed = text(from: bytes).trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.first == 0x7B else { return nil }
        return try? decoder.decode([String: JSONValue].self, from: Data(trimmed.utf8))
    }

    private static func text(from data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    // The pipe invokes this function's result on its reader threads. Only
    // stdout uses the decoder, and model callbacks run on the main queue.
    static func prepare(
        onMessage: @escaping @MainActor ([String: JSONValue]) -> Void,
        onStderr: @escaping @MainActor (String) -> Void
    ) -> ([Data], Bool) -> (() -> Void)? {
        let decoder = JSONDecoder()
        return { lines, isStdErr in
            if isStdErr {
                let diagnostics = lines.map { text(from: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard !diagnostics.isEmpty else { return nil }
                return { MainActor.assumeIsolated { diagnostics.forEach(onStderr) } }
            }
            let messages = lines.compactMap { decodeObject(from: $0, using: decoder) }
            guard !messages.isEmpty else { return nil }
            return { MainActor.assumeIsolated { messages.forEach(onMessage) } }
        }
    }
}

// MARK: - ACP Models

struct ACPAgentInfo: Codable, Equatable {
    let name: String
    let version: String
}

struct ACPAuthMethod: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let description: String?
}

struct ACPModelInfo: Codable, Identifiable, Equatable {
    let modelId: String
    let name: String
    var id: String { modelId }
}

struct ACPModeInfo: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let description: String?
}

struct ACPConfigChoice: Codable, Identifiable, Equatable {
    let value: String
    let name: String
    let description: String?
    var id: String { value }
}

struct ACPConfigOption: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let category: String?
    let type: String?
    var currentValue: String?
    let options: [ACPConfigChoice]?
}

struct ACPSlashCommand: Codable, Identifiable, Equatable {
    let name: String
    let description: String?
    var id: String { name }
}

struct ACPTierInfo: Codable, Equatable {
    let name: String
    let id: String?
    let upgradeUri: String?
}

struct ACPUsage: Codable, Equatable, Sendable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cachedReadTokens: Int = 0
    var cachedWriteTokens: Int = 0
    var thoughtTokens: Int = 0
    var totalTokens: Int = 0
}

struct ACPContextWindow: Equatable {
    var used: Int = 0
    var size: Int = 524_288
    var fraction: Double {
        guard size > 0 else { return 0 }
        return min(1.0, Double(used) / Double(size))
    }
}

struct ACPPermissionOption: Codable, Identifiable, Equatable {
    let optionId: String
    let name: String
    let kind: String?
    var id: String { optionId }
}

struct ACPToolCallPayload: Equatable {
    var toolCallId: String
    var name: String
    var title: String
    var kind: String
    var status: String?
    var argsSummary: String
    var outputText: String
    var diffOldText: String?
    var diffNewText: String?
    var diffPath: String?
}

struct ACPPendingPermission: Identifiable, Equatable {
    let rpcId: JSONRPCID
    let sessionId: String
    let toolCall: ACPToolCallPayload
    let options: [ACPPermissionOption]
    var id: JSONRPCID { rpcId }

    var preferredAllowOption: ACPPermissionOption? {
        if let once = options.first(where: { $0.kind == "allow_once" }) {
            return once
        }
        if let allow = options.first(where: { $0.kind?.hasPrefix("allow") == true }) {
            return allow
        }
        return options.first { option in
            let lowerId = option.optionId.lowercased()
            let isReject = option.kind?.contains("reject") == true
                || lowerId.contains("deny")
                || lowerId.contains("reject")
            return !isReject && lowerId.contains("allow")
        }
    }

    var preferredRejectOption: ACPPermissionOption? {
        if let once = options.first(where: { $0.kind == "reject_once" }) {
            return once
        }
        if let reject = options.first(where: { $0.kind?.contains("reject") == true }) {
            return reject
        }
        return options.first { option in
            let lowerId = option.optionId.lowercased()
            return lowerId.contains("deny") || lowerId.contains("reject")
        }
    }
}

enum ACPPlanStepStatus: String, Codable, Equatable, Sendable {
    case pending
    case inProgress = "in_progress"
    case done
    case skipped
    case failed

    init(wireValue: String?) {
        switch wireValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "done", "completed", "complete": self = .done
        case "in_progress", "in-progress", "running", "active": self = .inProgress
        case "skipped", "cancelled", "canceled": self = .skipped
        case "failed", "error": self = .failed
        default: self = .pending
        }
    }
}

struct ACPPlanStep: Identifiable, Codable, Equatable, Sendable {
    var index: Int
    var title: String
    var status: ACPPlanStepStatus
    var priority: String?
    var id: String { "\(index)-\(title)" }

    static func parseList(_ values: [JSONValue]) -> [ACPPlanStep] {
        var steps: [ACPPlanStep] = []
        steps.reserveCapacity(values.count)
        for val in values {
            guard let o = val.objectValue else { continue }
            let title = (o["content"]?.stringValue ?? o["title"]?.stringValue ?? o["description"]?.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let status = ACPPlanStepStatus(wireValue: o["status"]?.stringValue)
            steps.append(ACPPlanStep(
                index: steps.count,
                title: title,
                status: status,
                priority: o["priority"]?.stringValue
            ))
        }
        return steps
    }
}

struct ACPSessionSummary: Identifiable, Equatable {
    let sessionId: String
    let title: String
    let cwd: String?
    let updatedAt: String?
    var id: String { sessionId }
}

struct ACPInitializeResult {
    let protocolVersion: Int
    let agentInfo: ACPAgentInfo
    let authMethods: [ACPAuthMethod]
    let supportsImages: Bool
    let supportsLoadSession: Bool
}

struct ACPSessionCreateResult {
    let sessionId: String
    let availableModels: [ACPModelInfo]
    let currentModelId: String?
    let availableModes: [ACPModeInfo]
    let currentModeId: String?
    let configOptions: [ACPConfigOption]
    let tier: ACPTierInfo?
}

struct ACPPromptResult {
    let stopReason: String
    let usage: ACPUsage?
}

enum ACPEvent {
    case textDelta(sessionId: String, text: String)
    case thoughtDelta(sessionId: String, text: String)
    case toolCall(sessionId: String, payload: ACPToolCallPayload)
    case toolCallUpdate(sessionId: String, payload: ACPToolCallPayload)
    case permissionRequest(ACPPendingPermission)
    case permissionResolved(rpcId: JSONRPCID, sessionId: String)
    case planUpdate(sessionId: String, steps: [ACPPlanStep])
    case availableCommands(sessionId: String, commands: [ACPSlashCommand])
    case usageUpdate(sessionId: String, used: Int, size: Int)
    case sessionTitleUpdate(sessionId: String, title: String)
    case modeUpdate(sessionId: String, modeId: String)
    case configOptionsUpdate(sessionId: String, options: [ACPConfigOption])
    case stderrLine(String)
}

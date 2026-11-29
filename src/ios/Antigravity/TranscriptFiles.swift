import Foundation

/// Keeps the most recent unsaved snapshot for each conversation.
final class TranscriptFiles: @unchecked Sendable {
    private struct Write {
        let revision = UUID()
        let messages: [ChatMessage]
        let completion: @Sendable (Result<Void, Error>) -> Void
    }

    let directory: URL
    private let queue = DispatchQueue(label: "io.github.jayvoidba.antigravity.transcripts", qos: .utility)
    private let lock = NSLock()
    // Both dictionaries are protected by lock. The encoder is used only on queue.
    private var pending: [String: Write] = [:]
    private var scheduled: [String: UUID] = [:]
    private lazy var encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    init(directory: URL) {
        self.directory = directory
    }

    // Completion runs on the writer queue for snapshots that reach a write attempt.
    func save(
        _ messages: [ChatMessage], for sessionId: String,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        lock.lock()
        defer { lock.unlock() }
        pending[sessionId] = Write(messages: messages, completion: completion)
        scheduleWrite(for: sessionId)
    }

    func loadMessages(for sessionId: String) -> [ChatMessage] {
        lock.lock()
        let snapshot = pending[sessionId]?.messages
        lock.unlock()
        if let snapshot { return snapshot }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url(for: sessionId)),
              let transcript = try? decoder.decode(SessionTranscript.self, from: data) else { return [] }
        return transcript.messages
    }

    func exportMarkdown(for session: ChatSession) async -> String {
        guard !Task.isCancelled else { return "" }
        let messages = loadMessages(for: session.id)
        var lines: [String] = ["# \(session.title)", "", "- Workspace: `\(session.workspacePath)`", "- Model: `\(session.modelId)`", ""]
        for m in messages {
            guard !Task.isCancelled else { return "" }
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

    func remove(_ sessionIds: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        for id in sessionIds {
            pending.removeValue(forKey: id)
            scheduled.removeValue(forKey: id)
        }
        // A write already in progress will finish before its file is removed.
        queue.async {
            for id in sessionIds {
                try? FileManager.default.removeItem(at: self.url(for: id))
            }
        }
    }

    func flush() {
        lock.lock()
        // Give the latest snapshot of a failed write another chance before suspension.
        for id in pending.keys { scheduleWrite(for: id) }
        lock.unlock()
        queue.sync {}
    }

    private func url(for sessionId: String) -> URL {
        directory.appendingPathComponent("\(sessionId).json")
    }

    // Called with lock held. Each queue slot picks up the newest snapshot when it runs.
    private func scheduleWrite(for sessionId: String) {
        guard scheduled[sessionId] == nil else { return }
        let ticket = UUID()
        scheduled[sessionId] = ticket
        queue.async {
            guard let write = self.takeWrite(for: sessionId, ticket: ticket) else { return }
            let result = Result {
                let transcript = SessionTranscript(sessionId: sessionId, messages: write.messages)
                let data = try self.encoder.encode(transcript)
                try data.write(to: self.url(for: sessionId), options: .atomic)
            }
            if case .success = result {
                self.lock.lock()
                if self.pending[sessionId]?.revision == write.revision {
                    self.pending.removeValue(forKey: sessionId)
                }
                self.lock.unlock()
            }
            write.completion(result)
        }
    }

    private func takeWrite(for sessionId: String, ticket: UUID) -> Write? {
        lock.lock()
        defer { lock.unlock() }
        guard scheduled[sessionId] == ticket else { return nil }
        scheduled.removeValue(forKey: sessionId)
        return pending[sessionId]
    }
}

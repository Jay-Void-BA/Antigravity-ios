import Foundation

struct ConversationSearchHit: Identifiable, Sendable {
    let id: String
    let snippet: String?
}

actor ConversationSearch {
    // Decode the searchable fields without retaining attachments, tool outputs, or diffs.
    private struct Transcript: Decodable {
        let messages: [Message]

        struct Message: Decodable {
            let text: String
            let blocks: [Block]

            struct Block: Decodable {
                let content: String
            }
        }

        var cacheCost: Int {
            messages.reduce(0) { cost, message in
                let messageCost = MemoryLayout<Message>.stride + message.text.utf8.count
                return message.blocks.reduce(cost + messageCost) { total, block in
                    total + MemoryLayout<Message.Block>.stride + block.content.utf8.count
                }
            }
        }
    }

    private final class CachedTranscript {
        let revision: UInt64
        let transcript: Transcript

        init(revision: UInt64, transcript: Transcript) {
            self.revision = revision
            self.transcript = transcript
        }
    }

    private let cache = NSCache<NSString, CachedTranscript>()
    private let decoder = JSONDecoder()

    init() {
        cache.countLimit = 96
        cache.totalCostLimit = 8 * 1024 * 1024
    }

    func search(
        query: String, sessions: [ChatSession], directory: URL, revisions: [String: UInt64]
    ) -> [ConversationSearchHit] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return sessions.map { .init(id: $0.id, snippet: nil) } }

        var hits: [ConversationSearchHit] = []
        for session in sessions {
            guard !Task.isCancelled else { return [] }
            if session.title.range(of: term, options: .caseInsensitive) != nil ||
                session.lastMessagePreview.range(of: term, options: .caseInsensitive) != nil {
                hits.append(.init(id: session.id, snippet: nil))
                continue
            }
            if let transcript = loadTranscript(for: session.id, in: directory, revision: revisions[session.id] ?? 0),
               let snippet = firstSnippet(in: transcript, matching: term) {
                hits.append(.init(id: session.id, snippet: snippet))
            }
        }
        return hits
    }

    func removeSessions(_ ids: Set<String>) {
        for id in ids {
            cache.removeObject(forKey: id as NSString)
        }
    }

    private func loadTranscript(for id: String, in directory: URL, revision: UInt64) -> Transcript? {
        let key = id as NSString
        if let entry = cache.object(forKey: key), entry.revision == revision {
            return entry.transcript
        }
        let url = directory.appendingPathComponent("\(id).json")
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !Task.isCancelled,
              let transcript = try? decoder.decode(Transcript.self, from: data), !Task.isCancelled else {
            return nil
        }
        // Charge only the fields the cache retains. Full logs and diffs may
        // dominate the file size without taking up space in this projection.
        let cost = transcript.cacheCost
        if cost <= cache.totalCostLimit {
            cache.setObject(CachedTranscript(revision: revision, transcript: transcript), forKey: key, cost: cost)
        }
        return transcript
    }

    private func firstSnippet(in transcript: Transcript, matching term: String) -> String? {
        for message in transcript.messages {
            guard !Task.isCancelled else { return nil }
            if let snippet = snippet(in: message.text, matching: term) {
                return snippet
            }
            for block in message.blocks {
                guard !Task.isCancelled else { return nil }
                if let snippet = snippet(in: block.content, matching: term) {
                    return snippet
                }
            }
        }
        return nil
    }

    private func snippet(in text: String, matching term: String) -> String? {
        guard let range = text.range(of: term, options: .caseInsensitive) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -25, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 65, limitedBy: text.endIndex) ?? text.endIndex
        let prefix = start > text.startIndex ? "..." : ""
        let suffix = end < text.endIndex ? "..." : ""
        return prefix + text[start..<end].replacingOccurrences(of: "\n", with: " ") + suffix
    }
}

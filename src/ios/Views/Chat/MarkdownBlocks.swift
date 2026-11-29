import Foundation

enum MarkdownBlock: Equatable {
    case prose(String)
    case code(language: String, content: String)
    case quote(String)
    case heading(level: Int, text: String)
    case divider

    private static let whitespace = CharacterSet.whitespaces
    private static let markers = Set("#>_*-`".unicodeScalars)

    static func parse(_ text: String) -> [Self] {
        let lines = lineRanges(in: text)
        var blocks: [Self] = []
        var index = 0
        var proseStart = 0

        func content(from start: Int, to end: Int) -> Substring {
            guard start < end else { return "" }
            return text[lines[start].lowerBound..<lines[end - 1].upperBound]
        }

        func markerLine(_ index: Int) -> String? {
            let line = text[lines[index]]
            guard let first = line.unicodeScalars.first(where: { !whitespace.contains($0) }),
                  markers.contains(first) else { return nil }
            return line.trimmingCharacters(in: whitespace)
        }

        func flushProse(upTo end: Int) {
            let prose = content(from: proseStart, to: end).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prose.isEmpty { blocks.append(.prose(prose)) }
        }

        while index < lines.count {
            guard let marker = markerLine(index) else {
                index += 1
                continue
            }
            if marker.hasPrefix("```") {
                flushProse(upTo: index)
                let language = marker.dropFirst(3).trimmingCharacters(in: whitespace)
                index += 1
                let start = index
                while index < lines.count, markerLine(index)?.hasPrefix("```") != true { index += 1 }
                blocks.append(.code(language: language, content: String(content(from: start, to: index))))
                if index < lines.count { index += 1 }
            } else if marker == "---" || marker == "***" || marker == "___" {
                flushProse(upTo: index)
                blocks.append(.divider)
                index += 1
            } else if marker.hasPrefix("> ") {
                flushProse(upTo: index)
                var quotes: [String] = []
                while index < lines.count, let line = markerLine(index), line.hasPrefix("> ") {
                    quotes.append(String(line.dropFirst(2)))
                    index += 1
                }
                blocks.append(.quote(quotes.joined(separator: "\n")))
            } else {
                let level = marker.prefix(while: { $0 == "#" }).count
                guard (1...4).contains(level), marker.dropFirst(level).hasPrefix(" ") else {
                    index += 1
                    continue
                }
                flushProse(upTo: index)
                blocks.append(.heading(level: level, text: String(marker.dropFirst(level + 1))))
                index += 1
            }
            proseStart = index
        }
        flushProse(upTo: lines.count)
        return blocks
    }

    private static func lineRanges(in text: String) -> [Range<String.Index>] {
        let bytes = text.utf8
        if !bytes.contains(13) {
            return bytes.split(separator: 10, omittingEmptySubsequences: false).map { $0.startIndex..<$0.endIndex }
        }

        // Keep Foundation's existing split behavior for CRLF input.
        var start = bytes.startIndex
        return text.components(separatedBy: "\n").map { line in
            let end = bytes.index(start, offsetBy: line.utf8.count)
            let range = start..<end
            start = end == bytes.endIndex ? end : bytes.index(after: end)
            return range
        }
    }
}

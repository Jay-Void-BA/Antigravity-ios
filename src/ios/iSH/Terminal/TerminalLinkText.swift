/// Text passed to the link detector, with terminal row wraps removed.
struct TerminalLinkText {
    let text: String
    let utf16Count: Int
    private let joinedOffsets: [Int]

    // Keep the scanner's existing soft-wrap heuristic and only check the neighbors
    // of line breaks. Moving UTF-16 units together preserves surrogate pairs.
    private static let urlBody = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:/?#[]@!$&'()*+,;=%".utf16
    )

    init(_ original: String) {
        var units = Array(original.utf16)
        var joins: [Int] = []
        var destination = 0
        for source in units.indices {
            let unit = units[source]
            if unit == 10, source > 0, source + 1 < units.count,
               Self.urlBody.contains(units[source - 1]), Self.urlBody.contains(units[source + 1]) {
                joins.append(destination)
                continue
            }
            if destination != source { units[destination] = unit }
            destination += 1
        }
        text = joins.isEmpty ? original : String(decoding: units.prefix(destination), as: UTF16.self)
        utf16Count = destination
        joinedOffsets = joins
    }

    /// Convert a detector offset back to the original UTF-16 string.
    func originalOffset(for offset: Int) -> Int {
        var lower = 0
        var upper = joinedOffsets.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if joinedOffsets[mid] <= offset {
                lower = mid + 1
            } else {
                upper = mid
            }
        }
        return offset + lower
    }
}

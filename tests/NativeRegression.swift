import Foundation

@main
struct NativeRegression {
    static func main() throws {
        let temp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        testASCIIPrefix()
        testTerminal()
        testManifest()
        try testArchive(in: temp, name: "sample.zip", entryCount: 3)
        try checkInvalidDirectory(in: temp)

        #if canImport(Compression)
        try extractSample(in: temp)
        #endif

        if CommandLine.arguments.count > 2 {
            let bundle = URL(fileURLWithPath: CommandLine.arguments[2])
            try checkDirectory(Data(contentsOf: bundle, options: .mappedIfSafe))
            #if canImport(Compression)
            let output = temp.appendingPathComponent("rootfs", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            try StreamingZIPExtractor.extract(zipURL: bundle, to: output, stripPrefix: "alpine-rootfs/")
            let meta = output.appendingPathComponent("meta.db")
            let database = output.appendingPathComponent("data/lib/apk/db/installed")
            precondition(FileManager.default.fileExists(atPath: meta.path))
            precondition(FileManager.default.fileExists(atPath: database.path))
            precondition(!FileManager.default.fileExists(atPath: output.appendingPathComponent("data/usr/local/bin/agy").path))
            #endif
        }
        print("Native terminal, ZIP, and updater checks passed")
    }

    private static func testASCIIPrefix() {
        precondition(agy_printable_ascii_prefix(nil, 0) == 0)
        var data = [UInt8](repeating: 0x61, count: 81)
        for stop: UInt8 in [0, 0x1b, 0x7f, 0x80, 0xff] {
            for index in data.indices {
                data[index] = stop
                let prefix = data.withUnsafeBufferPointer {
                    agy_printable_ascii_prefix($0.baseAddress, $0.count)
                }
                precondition(prefix == index)
                data[index] = 0x61
            }
        }
        data.withUnsafeBufferPointer {
            precondition(agy_printable_ascii_prefix($0.baseAddress, $0.count) == $0.count)
        }
    }

    private static func testTerminal() {
        let text = String(repeating: "foo bar foo bar", count: 20)
        let stream = Data((text + "\u{1B}[31m" + text + "你好\u{1B}]2;终端\u{7}\r\n").utf8)
        var fast: [String] = []
        var reference: [String] = []
        let parser = ANSIParser()
        for part in stream.chunks(of: 27) {
            parser.feed(part) { bytes in
                fast.append(contentsOf: bytes.map { String(UnicodeScalar($0)) })
            } action: { fast.append(describe($0)) }
        }
        ANSIParser().feed(Array(stream)) { reference.append(describe($0)) }
        precondition(fast == reference && fast.contains("OSC 2 终端") && fast.contains("你"))

        let style = CursorStyle(foreground: .indexed(4), attributes: .bold)
        let bytes = Array(text.utf8)
        for wrap in [true, false] {
            let batch = TerminalBuffer(cols: 19, rows: 4, maxScrollback: 5)
            let scalar = TerminalBuffer(cols: 19, rows: 4, maxScrollback: 5)
            bytes.withUnsafeBufferPointer { batch.writeASCII($0, style: style, autoWrap: wrap) }
            for byte in bytes { scalar.writeChar(Character(UnicodeScalar(byte)), style: style, autoWrap: wrap) }
            precondition(batch.grid == scalar.grid && Array(batch.scrollback) == Array(scalar.scrollback))
            precondition(batch.wrapPending == scalar.wrapPending && batch.cursorCol == scalar.cursorCol)
            precondition(batch.scrollbackHeadIndex == scalar.scrollbackHeadIndex)
        }
        let bounded = TerminalBuffer(cols: 19, rows: 4, maxScrollback: 5)
        bounded.scrollUp(10_000)
        assert(bounded.scrollback.count == 5 && bounded.scrollbackHeadIndex == 9995)
        var recovered: [String] = []
        let limits = "\u{1B}[" + String(repeating: "9", count: 100) + "S"
            + "\u{1B}[" + String(repeating: "0;", count: 300) + "m"
            + "\u{1B}]0;" + String(repeating: " ", count: 70_000) + "\u{7}ok"
        ANSIParser().feed(Array(limits.utf8)) { recovered.append(describe($0)) }
        precondition(recovered == ["CSI [2147483647] - S", "o", "k"])
    }

    private static func describe(_ action: ParsedAction) -> String {
        switch action {
        case .printable(let char): return String(char)
        case .csiDispatch(let params, let intermediate, let final):
            return "CSI \(params) \(intermediate ?? "-") \(final)"
        case .escDispatch(let char): return "ESC \(char)"
        case .oscDispatch(let command, let payload): return "OSC \(command) \(payload)"
        case .controlChar(let byte): return "control \(byte)"
        }
    }

    private static func testManifest() {
        let hash = String(repeating: "a", count: 128)
        let origin = "https://example.com/agy.tar.gz"
        precondition(AgyReleaseManifest(version: "1.5.19-rc.1", url: origin, sha512: hash).validatedDownloadURL != nil)
        let invalid = [
            AgyReleaseManifest(version: "", url: origin, sha512: hash),
            AgyReleaseManifest(version: "1.0 2026", url: origin, sha512: hash),
            AgyReleaseManifest(version: "1.0", url: "http://example.com/agy.tar.gz", sha512: hash),
            AgyReleaseManifest(version: "1.0", url: origin, sha512: "unknown"),
        ]
        precondition(invalid.allSatisfy { $0.validatedDownloadURL == nil })
    }

    private static func testArchive(in temp: URL, name: String, entryCount: Int) throws {
        let bytes = try Data(contentsOf: temp.appendingPathComponent(name), options: .mappedIfSafe)
        try checkDirectory(bytes, expected: entryCount)
    }

    private static func checkDirectory(_ archive: Data, expected: Int? = nil) throws {
        archive.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var directory = AGYZipDirectory()
            precondition(agy_zip_directory(bytes.baseAddress, bytes.count, &directory) == 1)
            if let expected { precondition(Int(directory.count) == expected) }
            var cursor = directory.start
            for _ in 0..<directory.count {
                var entry = AGYZipEntry()
                precondition(agy_zip_entry(bytes.baseAddress, bytes.count, cursor,
                                          directory.start, directory.end, &entry) == 1)
                cursor = entry.next
            }
            precondition(cursor == directory.end)
        }
    }

    private static func checkInvalidDirectory(in temp: URL) throws {
        let archive = try Data(contentsOf: temp.appendingPathComponent("short.zip"))
        archive.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var directory = AGYZipDirectory()
            precondition(agy_zip_directory(bytes.baseAddress, bytes.count, &directory) == 0)
        }
    }

    #if canImport(Compression)
    private static func extractSample(in temp: URL) throws {
        let root = temp.appendingPathComponent("extract", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try StreamingZIPExtractor.extract(zipURL: temp.appendingPathComponent("sample.zip"),
                                          to: root, stripPrefix: "alpine-rootfs/")
        let stored = try String(contentsOf: root.appendingPathComponent("notes..txt"), encoding: .utf8)
        let deflated = try String(contentsOf: root.appendingPathComponent("data/hello.txt"), encoding: .utf8)
        precondition(stored == "normal contents" && deflated == String(repeating: "Alpine\n", count: 47000))
        let damaged = temp.appendingPathComponent("reject-crc", isDirectory: true)
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: false)
        do {
            try StreamingZIPExtractor.extract(zipURL: temp.appendingPathComponent("damaged.zip"),
                                              to: damaged, stripPrefix: "alpine-rootfs/")
            preconditionFailure("CRC check accepted changed content")
        } catch StreamingZIPExtractor.ArchiveError.corruptEntry {
            // Expected integrity failure.
        }
    }
    #endif
}

private extension Data {
    func chunks(of limit: Int) -> [Data] {
        stride(from: 0, to: count, by: limit).map { Data(self[$0..<Swift.min($0 + limit, count)]) }
    }
}

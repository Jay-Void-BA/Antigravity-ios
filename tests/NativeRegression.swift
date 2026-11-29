import Foundation
#if canImport(SQLite3)
import SQLite3
#endif

@main
struct NativeRegression {
    static func main() async throws {
        let temp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        testASCIIPrefix()
        testTerminal()
        testTerminalLinkOffsets()
        try await testFileBrowser(in: temp)
        try testFileImport(in: temp)
        testManifest()
        try testArchive(in: temp, name: "sample.zip", entryCount: 3)
        try checkInvalidDirectory(in: temp)
        #if canImport(SQLite3)
        try testFakefsMetadata(in: temp)
        #endif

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
        print("Native terminal, ZIP, updater, and file browser checks passed")
    }

    private static func testTerminalLinkOffsets() {
        let original = "👩🏽‍💻 https://exa\nmple.com/de\nmo\n 工具完成"
        let compact = TerminalLinkText(original)
        precondition(compact.text == "👩🏽‍💻 https://example.com/demo\n 工具完成")
        let match = (compact.text as NSString).range(of: "https://example.com/demo")
        let start = compact.originalOffset(for: match.location)
        let end = compact.originalOffset(for: match.location + match.length)
        let recovered = (original as NSString).substring(with: NSRange(location: start, length: end - start))
        precondition(recovered == "https://exa\nmple.com/de\nmo")
        precondition(compact.originalOffset(for: compact.utf16Count) == original.utf16.count)
        let unchanged = "https://example.com\n 🧪"
        precondition(TerminalLinkText(unchanged).text == unchanged)
    }

    private static func testFileBrowser(in temp: URL) async throws {
        let directory = temp.appendingPathComponent("file-browser", isDirectory: true)
        let folder = directory.appendingPathComponent("folder", isDirectory: true)
        let text = directory.appendingPathComponent("hello.txt")
        let hidden = directory.appendingPathComponent(".hidden")
        let binary = directory.appendingPathComponent("binary")
        let big = directory.appendingPathComponent("large")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("nested"))
        try Data("こんにちは 👋\n".utf8).write(to: text)
        try Data().write(to: hidden)
        try Data([0xff]).write(to: binary)
        try Data().write(to: big)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 64 * 1024 * 1024)
        try handle.close()

        let visible = await FileBrowserIO.list(in: directory, showHidden: false)
        let all = await FileBrowserIO.list(in: directory, showHidden: true)
        precondition(visible.map(\.name) == ["folder", "binary", "hello.txt", "large"])
        precondition(visible.first?.isDirectory == true && visible.last?.size == 64 * 1024 * 1024)
        precondition(all.count == visible.count + 1 && all.contains { $0.name == ".hidden" })

        let loaded = await FileBrowserIO.readEditableText(at: text)
        let empty = await FileBrowserIO.readEditableText(at: hidden)
        let invalid = await FileBrowserIO.readEditableText(at: binary)
        let oversized = await FileBrowserIO.readEditableText(at: big)
        let notAFile = await FileBrowserIO.readEditableText(at: folder)
        precondition(loaded == "こんにちは 👋\n" && empty == "")
        precondition(invalid == nil && oversized == nil && notAFile == nil)
    }

    private static func testFileImport(in temp: URL) throws {
        enum FixtureError: Error { case registrationFailed }
        let fm = FileManager.default
        let originals = temp.appendingPathComponent("import-originals", isDirectory: true)
        let destination = originals.appendingPathComponent("project", isDirectory: true)
        let source = temp.appendingPathComponent("import-source", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let old = destination.appendingPathComponent("old.txt")
        let new = destination.appendingPathComponent("新.txt")
        try Data("original".utf8).write(to: old)
        try Data("replacement".utf8).write(to: source.appendingPathComponent(new.lastPathComponent))

        do {
            try FileBrowserIO.importItem(from: source.appendingPathComponent("missing"), to: destination) {
                preconditionFailure("Registered a missing source")
            }
            preconditionFailure("Imported a missing source")
        } catch is CocoaError {
            let saved = try Data(contentsOf: old)
            precondition(saved == Data("original".utf8))
        }

        do {
            try FileBrowserIO.importItem(from: source, to: destination) {
                precondition(fm.fileExists(atPath: new.path))
                throw FixtureError.registrationFailed
            }
            preconditionFailure("Reported a successful import despite failed metadata registration")
        } catch FixtureError.registrationFailed {
            let saved = try Data(contentsOf: old)
            precondition(saved == Data("original".utf8) && !fm.fileExists(atPath: new.path))
        }

        try FileBrowserIO.importItem(from: source, to: destination) {
            let installed = try Data(contentsOf: new)
            precondition(installed == Data("replacement".utf8))
        }
        let remaining = try fm.contentsOfDirectory(atPath: originals.path)
        precondition(remaining == ["project"] && !fm.fileExists(atPath: old.path))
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
        do {
            try StreamingZIPExtractor.extract(zipURL: temp.appendingPathComponent("sample.zip"),
                                              to: root, stripPrefix: "alpine-rootfs/")
            preconditionFailure("Extraction overwrote an existing file")
        } catch StreamingZIPExtractor.ArchiveError.corruptEntry {
            let contents = try String(contentsOf: root.appendingPathComponent("notes..txt"), encoding: .utf8)
            precondition(contents == stored)
        }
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

    #if canImport(SQLite3)
    private static func testFakefsMetadata(in temp: URL) throws {
        let database = temp.appendingPathComponent("fakefs-test.db")
        var db: OpaquePointer?
        precondition(sqlite3_open(database.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        func execute(_ sql: String) {
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        func count(_ expression: String) -> Int64 {
            var statement: OpaquePointer?
            precondition(sqlite3_prepare_v2(db, expression, -1, &statement, nil) == SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            precondition(sqlite3_step(statement) == SQLITE_ROW)
            return sqlite3_column_int64(statement, 0)
        }

        execute("""
        PRAGMA journal_mode = WAL;
        CREATE TABLE stats (inode INTEGER PRIMARY KEY, stat BLOB);
        CREATE TABLE paths (path BLOB PRIMARY KEY, inode INTEGER REFERENCES stats(inode));
        CREATE INDEX inode_to_path ON paths (inode, path);
        """)
        let initialParent = FakefsMetadata.Entry(path: "/root", mode: 0o040700)
        let autoParent = FakefsMetadata.Entry(path: "/root", mode: 0o040755, keepExisting: true)
        let child = FakefsMetadata.Entry(path: "/root/中文", mode: 0o100644)
        try FakefsMetadata.write([initialParent, autoParent, child], to: database)
        precondition(count("SELECT count(*) FROM paths") == 2)
        precondition(count("SELECT count(*) FROM stats WHERE hex(stat) = 'C0410000000000000000000000000000'") == 1)
        let childInode = count("SELECT inode FROM paths WHERE path = CAST('/root/中文' AS BLOB)")
        try FakefsMetadata.write([.init(path: child.path, mode: 0o100755)], to: database)
        precondition(count("SELECT inode FROM paths WHERE path = CAST('/root/中文' AS BLOB)") == childInode)
        precondition(count("SELECT count(*) FROM stats WHERE hex(stat) = 'ED810000000000000000000000000000'") == 1)

        execute("""
        CREATE TRIGGER fail_path BEFORE INSERT ON paths WHEN NEW.path = CAST('/broken' AS BLOB)
        BEGIN SELECT RAISE(ABORT, 'test constraint'); END;
        """)
        do {
            try FakefsMetadata.write([.init(path: "/attempt", mode: 0o100644), .init(path: "/broken", mode: 0o100644)],
                                     to: database)
            preconditionFailure("The metadata transaction accepted a failed insert")
        } catch {
            precondition(count("SELECT count(*) FROM paths") == 2)
            precondition(count("SELECT count(*) FROM stats") == 2)
        }
        try FakefsMetadata.write([.init(path: "/attempt", mode: 0o100644)], to: database)
        precondition(count("SELECT count(*) FROM paths JOIN stats USING (inode)") == 3)

        try FakefsMetadata.write([.init(path: "/root-other", mode: 0o040755)], to: database)
        execute("INSERT INTO paths (path, inode) VALUES (CAST('/linked' AS BLOB), \(childInode))")
        try FakefsMetadata.remove("/root", from: database)
        precondition(count("SELECT count(*) FROM paths") == 3)
        precondition(count("SELECT count(*) FROM paths JOIN stats USING (inode)") == 3)
        precondition(count("SELECT count(*) FROM paths WHERE path = CAST('/root-other' AS BLOB)") == 1)
        precondition(count("SELECT inode FROM paths WHERE path = CAST('/linked' AS BLOB)") == childInode)
    }
    #endif
}

private extension Data {
    func chunks(of limit: Int) -> [Data] {
        stride(from: 0, to: count, by: limit).map { Data(self[$0..<Swift.min($0 + limit, count)]) }
    }
}

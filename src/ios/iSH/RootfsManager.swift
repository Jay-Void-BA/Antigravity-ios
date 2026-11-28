//
//  RootfsManager.swift
//  Antigravity for iOS — Alpine Linux aarch64 Rootfs Lifecycle & Streaming ZIP Extractor
//  Adapted from OpenMinis/OpenMinis (GPL-3.0) with low-RAM streaming deflate extraction.
//

import Foundation
import Compression
import SQLite3

final class RootfsManager {
    static let shared = RootfsManager()
    private let logger = AppLogger(category: "RootfsManager")

    private(set) var didResetWhileBooted = false
    private let currentArch = "aarch64"

    private init() {}

    var rootfsPath: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("alpine-rootfs")
    }

    var dataPath: URL {
        rootfsPath.appendingPathComponent("data")
    }

    var workspacePath: URL {
        dataPath.appendingPathComponent("root/workspace")
    }

    private var archTagPath: URL {
        rootfsPath.appendingPathComponent(".arch")
    }

    var isInstalled: Bool {
        guard FileManager.default.fileExists(atPath: dataPath.path) else { return false }
        guard let tag = try? String(contentsOf: archTagPath, encoding: .utf8) else { return false }
        return tag.trimmingCharacters(in: .whitespacesAndNewlines) == currentArch
    }

    func installIfNeeded(progress: ((Double, String) -> Void)? = nil) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: rootfsPath.path) && !isInstalled {
            logger.warning("Rootfs arch tag missing or mismatched — reinstalling \(currentArch)")
            try discardOldRootfs()
        }
        guard !isInstalled else {
            progress?(1.0, "Alpine Linux ready")
            return
        }

        guard let zipURL = Bundle.main.url(forResource: "alpine-rootfs", withExtension: "zip") else {
            throw NSError(domain: "RootfsManager", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "alpine-rootfs.zip not found in app bundle"
            ])
        }

        logger.info("Extracting Alpine Linux aarch64 rootfs from \(zipURL.lastPathComponent)")
        try fm.createDirectory(at: rootfsPath, withIntermediateDirectories: true)
        try StreamingZIPExtractor.extract(zipURL: zipURL, to: rootfsPath, stripPrefix: "alpine-rootfs/", progress: progress)

        try currentArch.write(to: archTagPath, atomically: true, encoding: .utf8)

        let subdirs = [
            "root/workspace",
            "root/.local/bin",
            "root/.gemini/antigravity-cli",
            "var/antigravity/attachments",
            "var/antigravity/mounts",
            "tmp"
        ]
        for subdir in subdirs {
            let dirURL = dataPath.appendingPathComponent(subdir)
            try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            ensureParentDirsInMetaDB(for: "/" + subdir)
            ensureFakefsMetadata(for: "/" + subdir, isDirectory: true, mode: subdir == "tmp" ? 0o041777 : 0o040755)
        }

        UserDefaults.standard.set(true, forKey: "rootfs.freshInstall")
        progress?(1.0, "Alpine Linux installed")
        logger.info("Rootfs installation complete at \(rootfsPath.path)")
    }

    @discardableResult
    func reset(keepUserData: Bool = false) throws -> URL? {
        let fm = FileManager.default
        var backupURL: URL?

        if keepUserData {
            let userDataPath = dataPath.appendingPathComponent("root")
            if fm.fileExists(atPath: userDataPath.path) {
                let backupPath = fm.temporaryDirectory
                    .appendingPathComponent("rootfs-backup-\(Int(Date().timeIntervalSince1970))")
                    .appendingPathComponent("root")
                try fm.createDirectory(at: backupPath.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: userDataPath, to: backupPath)
                backupURL = backupPath
            }
        }

        if fm.fileExists(atPath: rootfsPath.path) {
            try discardOldRootfs()
        }
        if ISHKernel.shared.isBooted {
            didResetWhileBooted = true
        }
        return backupURL
    }

    func restoreUserData(from backupURL: URL) throws {
        guard isInstalled else {
            throw NSError(domain: "RootfsManager", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Rootfs not installed"
            ])
        }
        let fm = FileManager.default
        let userDataPath = dataPath.appendingPathComponent("root")
        if fm.fileExists(atPath: userDataPath.path) {
            try fm.removeItem(at: userDataPath)
        }
        try fm.copyItem(at: backupURL, to: userDataPath)
        registerSubtreeInMetaDB(hostRoot: userDataPath)
    }

    func applyDefaultMountOverlay() {
        guard let overlayURL = Bundle.main.url(forResource: "default_mount", withExtension: nil) else {
            return
        }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: overlayURL, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return
        }
        var count = 0
        while let fileURL = enumerator.nextObject() as? URL {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let relativePath = fileURL.path.replacingOccurrences(of: overlayURL.path, with: "")
            let destURL = dataPath.appendingPathComponent(relativePath)
            do {
                try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destURL.path) { try fm.removeItem(at: destURL) }
                try fm.copyItem(at: fileURL, to: destURL)

                let binDirs = ["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/local/bin/", "/usr/local/sbin/"]
                let posixMode: UInt16 = binDirs.contains(where: { relativePath.hasPrefix($0) }) ? 0o755 : 0o644
                ensureParentDirsInMetaDB(for: relativePath)
                ensureFakefsMetadata(for: relativePath, isDirectory: false, mode: 0o100000 | UInt32(posixMode))
                count += 1
            } catch {
                logger.error("Overlay error for \(relativePath): \(error.localizedDescription)")
            }
        }
        logger.info("Applied default_mount overlay (\(count) files)")
    }

    func hostURL(forLinuxPath linuxPath: String) -> URL {
        let trimmed = linuxPath.hasPrefix("/") ? String(linuxPath.dropFirst()) : linuxPath
        return dataPath.appendingPathComponent(trimmed)
    }

    func linuxPath(forHostURL url: URL) -> String? {
        let dataPrefix = dataPath.standardized.path
        let std = url.standardized.path
        if std == dataPrefix { return "/" }
        guard std.hasPrefix(dataPrefix + "/") else { return nil }
        return String(std.dropFirst(dataPrefix.count))
    }

    func getRootfsSize() throws -> Int64 {
        guard FileManager.default.fileExists(atPath: rootfsPath.path) else { return 0 }
        var totalSize: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: rootfsPath, includingPropertiesForKeys: [.fileSizeKey])
        while let fileURL = enumerator?.nextObject() as? URL {
            if let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                totalSize += Int64(size)
            }
        }
        return totalSize
    }

    private func discardOldRootfs() throws {
        let fm = FileManager.default
        do {
            try fm.removeItem(at: rootfsPath)
            return
        } catch {
            let parent = rootfsPath.deletingLastPathComponent()
            let aside = parent.appendingPathComponent(".alpine-rootfs-old-\(Int(Date().timeIntervalSince1970))")
            try fm.moveItem(at: rootfsPath, to: aside)
            try? fm.removeItem(at: aside)
        }
    }

    // MARK: - Fakefs meta.db SQLite helpers

    private static let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bindPathBlob(_ stmt: OpaquePointer, index: Int32, path: String) {
        let utf8 = Array(path.utf8)
        sqlite3_bind_blob(stmt, index, utf8, Int32(utf8.count), Self.SQLITE_TRANSIENT)
    }

    func ensureFakefsMetadata(for linuxPath: String, isDirectory: Bool, mode: UInt32? = nil) {
        let metaDBPath = rootfsPath.appendingPathComponent("meta.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(metaDBPath, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else { return }
        defer { sqlite3_close(db) }

        let effectiveMode: UInt32 = mode ?? (isDirectory ? 0o040755 : 0o100644)
        var statBytes = [UInt8](repeating: 0, count: 16)
        let leMode = effectiveMode.littleEndian
        withUnsafeBytes(of: leMode) { src in
            for i in 0..<4 { statBytes[i] = src[i] }
        }

        var checkStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT inode FROM paths WHERE path = ?", -1, &checkStmt, nil) == SQLITE_OK,
              let checkStmt else { return }
        defer { sqlite3_finalize(checkStmt) }

        bindPathBlob(checkStmt, index: 1, path: linuxPath)
        if sqlite3_step(checkStmt) == SQLITE_ROW {
            let existingInode = sqlite3_column_int64(checkStmt, 0)
            var updateStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE stats SET stat = ? WHERE inode = ?", -1, &updateStmt, nil) == SQLITE_OK,
               let updateStmt {
                sqlite3_bind_blob(updateStmt, 1, statBytes, Int32(statBytes.count), Self.SQLITE_TRANSIENT)
                sqlite3_bind_int64(updateStmt, 2, existingInode)
                sqlite3_step(updateStmt)
                sqlite3_finalize(updateStmt)
            }
            return
        }

        var insertStat: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO stats (stat) VALUES (?)", -1, &insertStat, nil) == SQLITE_OK,
              let insertStat else { return }
        defer { sqlite3_finalize(insertStat) }
        sqlite3_bind_blob(insertStat, 1, statBytes, Int32(statBytes.count), Self.SQLITE_TRANSIENT)
        guard sqlite3_step(insertStat) == SQLITE_DONE else { return }

        var insertPath: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO paths (path, inode) VALUES (?, last_insert_rowid())", -1, &insertPath, nil) == SQLITE_OK,
              let insertPath else { return }
        defer { sqlite3_finalize(insertPath) }
        bindPathBlob(insertPath, index: 1, path: linuxPath)
        sqlite3_step(insertPath)
    }

    func ensureParentDirsInMetaDB(for linuxPath: String) {
        var current = (linuxPath as NSString).deletingLastPathComponent
        var dirs: [String] = []
        while current != "/" && !current.isEmpty {
            dirs.append(current)
            current = (current as NSString).deletingLastPathComponent
        }
        for dir in dirs.reversed() {
            ensureFakefsMetadata(for: dir, isDirectory: true)
        }
    }

    func removeFakefsPath(_ linuxPath: String) {
        let metaDBPath = rootfsPath.appendingPathComponent("meta.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(metaDBPath, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else { return }
        defer { sqlite3_close(db) }

        var inodes: [Int64] = []
        let prefix = linuxPath.hasSuffix("/") ? linuxPath : linuxPath + "/"
        var selectStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT inode FROM paths WHERE path = ? OR substr(path, 1, ?) = ?", -1, &selectStmt, nil) == SQLITE_OK,
           let selectStmt {
            bindPathBlob(selectStmt, index: 1, path: linuxPath)
            sqlite3_bind_int(selectStmt, 2, Int32(Array(prefix.utf8).count))
            bindPathBlob(selectStmt, index: 3, path: prefix)
            while sqlite3_step(selectStmt) == SQLITE_ROW {
                inodes.append(sqlite3_column_int64(selectStmt, 0))
            }
            sqlite3_finalize(selectStmt)
        }
        guard !inodes.isEmpty else { return }

        var deletePaths: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM paths WHERE path = ? OR substr(path, 1, ?) = ?", -1, &deletePaths, nil) == SQLITE_OK,
           let deletePaths {
            bindPathBlob(deletePaths, index: 1, path: linuxPath)
            sqlite3_bind_int(deletePaths, 2, Int32(Array(prefix.utf8).count))
            bindPathBlob(deletePaths, index: 3, path: prefix)
            sqlite3_step(deletePaths)
            sqlite3_finalize(deletePaths)
        }
        var deleteStats: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM stats WHERE inode = ?", -1, &deleteStats, nil) == SQLITE_OK,
           let deleteStats {
            for inode in inodes {
                sqlite3_reset(deleteStats)
                sqlite3_bind_int64(deleteStats, 1, inode)
                sqlite3_step(deleteStats)
            }
            sqlite3_finalize(deleteStats)
        }
    }

    func registerSubtreeInMetaDB(hostRoot: URL, executablePaths: Set<String> = []) {
        let fm = FileManager.default
        guard let rootLinux = linuxPath(forHostURL: hostRoot) else { return }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: hostRoot.path, isDirectory: &isDir) else { return }

        ensureParentDirsInMetaDB(for: rootLinux)
        let rootMode: UInt32? = executablePaths.contains(rootLinux) ? 0o100755 : nil
        ensureFakefsMetadata(for: rootLinux, isDirectory: isDir.boolValue, mode: rootMode)
        guard isDir.boolValue else { return }

        var stack: [URL] = [hostRoot]
        while let dir = stack.popLast() {
            guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for child in children {
                guard let childLinux = linuxPath(forHostURL: child) else { continue }
                var childIsDir: ObjCBool = false
                fm.fileExists(atPath: child.path, isDirectory: &childIsDir)
                let mode: UInt32? = executablePaths.contains(childLinux) ? 0o100755 : nil
                ensureFakefsMetadata(for: childLinux, isDirectory: childIsDir.boolValue, mode: mode)
                if childIsDir.boolValue { stack.append(child) }
            }
        }
    }
}

// MARK: - Low-Memory Streaming ZIP Extractor (Compression framework)

enum StreamingZIPExtractor {
    private struct Entry {
        let path: String
        let isDirectory: Bool
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let compressionMethod: UInt16
        let localHeaderOffset: UInt64
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    static func extract(zipURL: URL, to destRoot: URL, stripPrefix: String, progress: ((Double, String) -> Void)? = nil) throws {
        let handle = try FileHandle(forReadingFrom: zipURL)
        defer { try? handle.close() }

        handle.seekToEndOfFile()
        let fileSize = handle.offsetInFile
        let searchSize = min(fileSize, UInt64(65557))
        handle.seek(toFileOffset: fileSize - searchSize)
        let tail = handle.readDataToEndOfFile()

        guard let eocdIdx = findEOCD(in: tail) else {
            throw NSError(domain: "StreamingZIPExtractor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid ZIP archive"])
        }
        let eocdPos = (fileSize - searchSize) + UInt64(eocdIdx)
        handle.seek(toFileOffset: eocdPos)
        let eocd = handle.readData(ofLength: 22)
        guard eocd.count == 22 else {
            throw NSError(domain: "StreamingZIPExtractor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Truncated ZIP EOCD"])
        }

        let entryCount = Int(readUInt16(eocd, at: 10))
        let centralDirOffset = UInt64(readUInt32(eocd, at: 16))
        handle.seek(toFileOffset: centralDirOffset)

        var entries: [Entry] = []
        entries.reserveCapacity(entryCount)
        for _ in 0..<entryCount {
            let hdr = handle.readData(ofLength: 46)
            guard hdr.count == 46, readUInt32(hdr, at: 0) == 0x02014B50 else { break }
            let method = readUInt16(hdr, at: 10)
            let compSize = UInt64(readUInt32(hdr, at: 20))
            let uncompSize = UInt64(readUInt32(hdr, at: 24))
            let nameLen = Int(readUInt16(hdr, at: 28))
            let extraLen = Int(readUInt16(hdr, at: 30))
            let commentLen = Int(readUInt16(hdr, at: 32))
            let localOffset = UInt64(readUInt32(hdr, at: 42))

            let nameData = handle.readData(ofLength: nameLen)
            let name = String(data: nameData, encoding: .utf8) ?? ""
            handle.seek(toFileOffset: handle.offsetInFile + UInt64(extraLen + commentLen))
            entries.append(Entry(
                path: name,
                isDirectory: name.hasSuffix("/"),
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                compressionMethod: method,
                localHeaderOffset: localOffset
            ))
        }

        let fm = FileManager.default
        let totalBytes = max(UInt64(1), entries.reduce(0) { $0 + $1.uncompressedSize })
        var writtenBytes: UInt64 = 0
        var lastReported: Double = -1

        for entry in entries {
            var rel = entry.path
            if rel.hasPrefix(stripPrefix) { rel = String(rel.dropFirst(stripPrefix.count)) }
            guard !rel.isEmpty, !rel.contains("..") else { continue }

            let dstURL = destRoot.appendingPathComponent(rel)
            let parent = dstURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: parent.path) {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            }

            if entry.isDirectory {
                if !fm.fileExists(atPath: dstURL.path) {
                    try fm.createDirectory(at: dstURL, withIntermediateDirectories: true)
                }
            } else {
                try extractEntry(entry, from: handle, to: dstURL)
                writtenBytes += entry.uncompressedSize
                let frac = min(0.99, Double(writtenBytes) / Double(totalBytes))
                if frac - lastReported >= 0.02 {
                    lastReported = frac
                    progress?(frac, "Extracting Alpine Linux & Antigravity (\(Int(frac * 100))%)...")
                }
            }
        }
    }

    private static func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for i in stride(from: data.count - 22, through: 0, by: -1) {
            if data[i] == 0x50 && data[i + 1] == 0x4B && data[i + 2] == 0x05 && data[i + 3] == 0x06 {
                return i
            }
        }
        return nil
    }

    private static func extractEntry(_ entry: Entry, from handle: FileHandle, to destURL: URL) throws {
        handle.seek(toFileOffset: entry.localHeaderOffset)
        let localHdr = handle.readData(ofLength: 30)
        guard localHdr.count == 30 else { return }
        let nameLen = UInt64(readUInt16(localHdr, at: 26))
        let extraLen = UInt64(readUInt16(localHdr, at: 28))
        handle.seek(toFileOffset: handle.offsetInFile + nameLen + extraLen)

        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) { try? fm.removeItem(at: destURL) }
        fm.createFile(atPath: destURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: destURL)
        defer { try? outHandle.close() }

        let chunkSize = 65536
        if entry.compressionMethod == 0 {
            var remaining = entry.compressedSize
            while remaining > 0 {
                let toRead = Int(min(UInt64(chunkSize), remaining))
                let chunk = handle.readData(ofLength: toRead)
                if chunk.isEmpty { break }
                outHandle.write(chunk)
                remaining -= UInt64(chunk.count)
            }
            return
        }

        guard entry.compressionMethod == 8 else {
            throw NSError(domain: "StreamingZIPExtractor", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Unsupported ZIP compression method \(entry.compressionMethod)"
            ])
        }

        let dummySrc = UnsafePointer<UInt8>(bitPattern: 1)!
        let dummyDst = UnsafeMutablePointer<UInt8>(bitPattern: 1)!
        var stream = compression_stream(dst_ptr: dummyDst, dst_size: 0, src_ptr: dummySrc, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw NSError(domain: "StreamingZIPExtractor", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to init zlib stream"])
        }
        defer { compression_stream_destroy(&stream) }

        let outBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { outBuf.deallocate() }

        var remaining = entry.compressedSize
        var done = false
        while !done {
            let chunk: Data
            if remaining > 0 {
                let toRead = Int(min(UInt64(chunkSize), remaining))
                chunk = handle.readData(ofLength: toRead)
                remaining -= UInt64(chunk.count)
            } else {
                chunk = Data()
            }
            let flags = Int32(remaining == 0 ? COMPRESSION_STREAM_FINALIZE.rawValue : 0)

            try chunk.withUnsafeBytes { rawBuf in
                let basePtr = rawBuf.bindMemory(to: UInt8.self).baseAddress ?? dummySrc
                stream.src_ptr = basePtr
                stream.src_size = chunk.count

                while true {
                    stream.dst_ptr = outBuf
                    stream.dst_size = chunkSize
                    let status = compression_stream_process(&stream, flags)
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 {
                        outHandle.write(Data(bytesNoCopy: outBuf, count: produced, deallocator: .none))
                    }
                    switch status {
                    case COMPRESSION_STATUS_OK:
                        if stream.src_size == 0 && stream.dst_size > 0 { return }
                    case COMPRESSION_STATUS_END:
                        done = true
                        return
                    default:
                        throw NSError(domain: "StreamingZIPExtractor", code: 5, userInfo: [
                            NSLocalizedDescriptionKey: "Deflate stream decode failed for \(entry.path)"
                        ])
                    }
                }
            }
        }
    }
}

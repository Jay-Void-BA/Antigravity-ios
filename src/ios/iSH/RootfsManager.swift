//
//  RootfsManager.swift
//  Antigravity for iOS — Alpine Linux aarch64 Rootfs Lifecycle & Streaming ZIP Extractor
//  Adapted from OpenMinis/OpenMinis (GPL-3.0) with low-RAM streaming deflate extraction.
//

import Foundation
import SQLite3

final class RootfsManager {
    static let shared = RootfsManager()
    private let logger = AppLogger(category: "RootfsManager")

    private(set) var didResetWhileBooted = false
    private let currentArch = "aarch64"
    private let lifecycleLock = NSLock()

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

    var alpineRelease: String {
        let fallback = "3.24.4"
        guard let file = try? FileHandle(forReadingFrom: dataPath.appendingPathComponent("etc/alpine-release")) else {
            return fallback
        }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 64),
              let text = String(data: data, encoding: .utf8) else { return fallback }
        let version = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2, components.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return fallback }
        return version
    }

    var alpineBranch: String {
        alpineRelease.split(separator: ".").prefix(2).joined(separator: ".")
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
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        let fm = FileManager.default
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
        let staging = rootfsPath.deletingLastPathComponent()
            .appendingPathComponent(".alpine-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        try StreamingZIPExtractor.extract(zipURL: zipURL, to: staging, stripPrefix: "alpine-rootfs/", progress: progress)
        guard fm.fileExists(atPath: staging.appendingPathComponent("data").path),
              fm.fileExists(atPath: staging.appendingPathComponent("meta.db").path) else {
            throw StreamingZIPExtractor.ArchiveError.invalid
        }
        try currentArch.write(to: staging.appendingPathComponent(archTagPath.lastPathComponent),
                              atomically: true, encoding: .utf8)
        try replaceDirectory(at: rootfsPath, with: staging)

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
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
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
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard isInstalled else {
            throw NSError(domain: "RootfsManager", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Rootfs not installed"
            ])
        }
        let fm = FileManager.default
        let userDataPath = dataPath.appendingPathComponent("root")
        let staging = dataPath.appendingPathComponent(".root-restore-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: backupURL, to: staging)
        try replaceDirectory(at: userDataPath, with: staging)
        registerSubtreeInMetaDB(hostRoot: userDataPath)
    }

    private func replaceDirectory(at destination: URL, with staged: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else {
            try fm.moveItem(at: staged, to: destination)
            return
        }
        let previous = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent)-previous-\(UUID().uuidString)")
        try fm.moveItem(at: destination, to: previous)
        do {
            try fm.moveItem(at: staged, to: destination)
        } catch {
            try fm.moveItem(at: previous, to: destination)
            throw error
        }
        try? fm.removeItem(at: previous)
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

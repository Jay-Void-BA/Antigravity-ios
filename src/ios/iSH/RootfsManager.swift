//
//  RootfsManager.swift
//  Antigravity for iOS — Alpine Linux aarch64 Rootfs Lifecycle & Streaming ZIP Extractor
//  Adapted from OpenMinis/OpenMinis (GPL-3.0) with low-RAM streaming deflate extraction.
//

import Foundation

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
        let subdirs = [
            "root/workspace",
            "root/.local/bin",
            "root/.gemini/antigravity-cli",
            "var/antigravity/attachments",
            "var/antigravity/mounts",
            "tmp"
        ]
        var metadata: [FakefsMetadata.Entry] = []
        let stagedData = staging.appendingPathComponent("data", isDirectory: true)
        for subdir in subdirs {
            try fm.createDirectory(at: stagedData.appendingPathComponent(subdir), withIntermediateDirectories: true)
            let path = "/" + subdir
            metadata.append(contentsOf: Self.parentMetadata(for: path))
            metadata.append(.init(path: path, mode: subdir == "tmp" ? 0o041777 : 0o040755))
        }
        try FakefsMetadata.write(metadata, to: staging.appendingPathComponent("meta.db"))
        try currentArch.write(to: staging.appendingPathComponent(archTagPath.lastPathComponent),
                              atomically: true, encoding: .utf8)
        try replaceDirectory(at: rootfsPath, with: staging)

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
        var metadata: [FakefsMetadata.Entry] = []
        var registeredParents = Set<String>()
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
                for parent in Self.parentMetadata(for: relativePath) where registeredParents.insert(parent.path).inserted {
                    metadata.append(parent)
                }
                metadata.append(.init(path: relativePath, mode: 0o100000 | UInt32(posixMode)))
                count += 1
            } catch {
                logger.error("Overlay error for \(relativePath): \(error.localizedDescription)")
            }
        }
        writeMetadata(metadata)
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

    func ensureFakefsMetadata(for linuxPath: String, isDirectory: Bool, mode: UInt32? = nil) {
        writeMetadata([.init(path: linuxPath, mode: mode ?? (isDirectory ? 0o040755 : 0o100644))])
    }

    func ensureParentDirsInMetaDB(for linuxPath: String) {
        writeMetadata(Self.parentMetadata(for: linuxPath))
    }

    private static func parentMetadata(for linuxPath: String) -> [FakefsMetadata.Entry] {
        var current = (linuxPath as NSString).deletingLastPathComponent
        var entries: [FakefsMetadata.Entry] = []
        while current != "/" && !current.isEmpty {
            entries.append(.init(path: current, mode: 0o040755, keepExisting: true))
            current = (current as NSString).deletingLastPathComponent
        }
        return entries.reversed()
    }

    private func writeMetadata(_ entries: [FakefsMetadata.Entry]) {
        do {
            try FakefsMetadata.write(entries, to: rootfsPath.appendingPathComponent("meta.db"))
        } catch {
            logger.error("Could not register Linux file metadata: \(error.localizedDescription)")
        }
    }

    func removeFakefsPath(_ linuxPath: String) {
        do {
            try FakefsMetadata.remove(linuxPath, from: rootfsPath.appendingPathComponent("meta.db"))
        } catch {
            logger.error("Could not remove Linux file metadata: \(error.localizedDescription)")
        }
    }

    func registerSubtreeInMetaDB(hostRoot: URL, executablePaths: Set<String> = []) {
        let fm = FileManager.default
        guard let rootLinux = linuxPath(forHostURL: hostRoot) else { return }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: hostRoot.path, isDirectory: &isDir) else { return }

        var entries = Self.parentMetadata(for: rootLinux)
        func append(_ path: String, directory: Bool) {
            let mode: UInt32 = directory ? 0o040755 : (executablePaths.contains(path) ? 0o100755 : 0o100644)
            entries.append(.init(path: path, mode: mode))
        }
        append(rootLinux, directory: isDir.boolValue)

        if isDir.boolValue, let enumerator = fm.enumerator(at: hostRoot, includingPropertiesForKeys: [.isDirectoryKey]) {
            while let child = enumerator.nextObject() as? URL {
                guard let childLinux = linuxPath(forHostURL: child),
                      let directory = try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else { continue }
                append(childLinux, directory: directory)
            }
        }
        writeMetadata(entries)
    }
}

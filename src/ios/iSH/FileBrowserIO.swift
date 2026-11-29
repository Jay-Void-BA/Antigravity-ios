import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct FileEntry: Identifiable, Sendable {
    let id: String
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
}

enum FileBrowserIO {
    static func importItem(from source: URL, to destination: URL, register: () throws -> Void) throws {
        let fm = FileManager.default
        let staged = fm.temporaryDirectory.appendingPathComponent("agy-import-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staged) }

        #if canImport(Darwin)
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        #endif
        try fm.copyItem(at: source, to: staged)
        try replaceItem(at: destination, with: staged, register: register)
    }

    static func replaceItem(at destination: URL, with staged: URL, register: () throws -> Void = {}) throws {
        let fm = FileManager.default
        let hadExisting = destination.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            var info = stat()
            return lstat(path, &info) == 0
        }
        let backup = destination.deletingLastPathComponent()
            .appendingPathComponent(".agy-replaced-\(UUID().uuidString)")
        if hadExisting { try fm.moveItem(at: destination, to: backup) }

        var installed = false
        do {
            try fm.moveItem(at: staged, to: destination)
            installed = true
            try register()
        } catch {
            if installed { try fm.removeItem(at: destination) }
            if hadExisting { try fm.moveItem(at: backup, to: destination) }
            throw error
        }
        if hadExisting { try? fm.removeItem(at: backup) }
    }

    static func list(in directory: URL, showHidden: Bool) async -> [FileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants]
        if !showHidden { options.insert(.skipsHiddenFiles) }
        guard !Task.isCancelled,
              let items = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys, options: options)
        else { return [] }

        let resourceKeys = Set(keys)
        var entries: [FileEntry] = []
        while !Task.isCancelled, let url = items.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: resourceKeys)
            entries.append(FileEntry(
                id: url.path, url: url, name: url.lastPathComponent,
                isDirectory: values?.isDirectory ?? false, size: Int64(values?.fileSize ?? 0)
            ))
        }
        guard !Task.isCancelled else { return [] }
        return entries.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    static func readEditableText(at url: URL) async -> String? {
        guard !Task.isCancelled else { return nil }
        let fd: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }

        // Check the opened file, including symlink targets. The read budget
        // also protects against a regular file growing after fstat.
        let limit = 2_000_000
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              (0..<Int64(limit)).contains(Int64(info.st_size)) else { return nil }

        var bytes = Data()
        bytes.reserveCapacity(Int(info.st_size))
        do {
            while !Task.isCancelled && bytes.count < limit {
                let count = min(limit - bytes.count, 64 * 1024)
                guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else {
                    return String(data: bytes, encoding: .utf8)
                }
                bytes.append(chunk)
            }
        } catch {
            return nil
        }
        return nil
    }
}

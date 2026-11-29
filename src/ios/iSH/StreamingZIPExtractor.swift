// SPDX-License-Identifier: GPL-3.0-only

import Compression
import Foundation
import Darwin

enum StreamingZIPExtractor {
    enum ArchiveError: LocalizedError {
        case invalid
        case corruptEntry(String)

        var errorDescription: String? {
            switch self {
            case .invalid: return "Invalid Alpine ZIP archive"
            case .corruptEntry(let path): return "Damaged ZIP entry: \(path)"
            }
        }
    }

    private struct Entry {
        let path: String
        let metadata: AGYZipEntry
    }

    private static let chunkSize = 64 * 1024

    // The caller supplies a fresh directory and publishes it only after extraction succeeds.
    static func extract(zipURL: URL, to destination: URL, stripPrefix: String,
                        progress: ((Double, String) -> Void)? = nil) throws {
        // The ZIP is a read-only app resource. Require a mapping to keep its
        // compressed contents off the heap while validating and extracting.
        let archive = try Data(contentsOf: zipURL, options: .alwaysMapped)
        try archive.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let entries = try readDirectory(bytes, stripPrefix: stripPrefix)
            let output = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: chunkSize)
            defer { output.deallocate() }

            let total = max(1, entries.reduce(Int64(0)) { $0 + Int64($1.metadata.uncompressed_size) })
            let fm = FileManager.default
            var createdDirectories: Set<URL> = [destination]
            var written: Int64 = 0
            var lastReported = -1.0
            for entry in entries {
                let target = destination.appendingPathComponent(entry.path)
                let directory = entry.path.hasSuffix("/")
                let parent = directory ? target : target.deletingLastPathComponent()
                if createdDirectories.insert(parent).inserted {
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                }
                if directory { continue }

                try extractFile(entry, from: bytes, output: output, to: target)
                written += Int64(entry.metadata.uncompressed_size)
                let fraction = min(0.99, Double(written) / Double(total))
                if fraction - lastReported >= 0.02 {
                    lastReported = fraction
                    progress?(fraction, "Extracting Alpine Linux & Antigravity (\(Int(fraction * 100))%)...")
                }
            }
        }
    }

    private static func readDirectory(_ bytes: UnsafeBufferPointer<UInt8>,
                                      stripPrefix: String) throws -> [Entry] {
        var directory = AGYZipDirectory()
        guard agy_zip_directory(bytes.baseAddress, bytes.count, &directory) == 1 else {
            throw ArchiveError.invalid
        }
        var entries: [Entry] = []
        entries.reserveCapacity(Int(directory.count))
        var paths: Set<String> = []
        var cursor = directory.start
        for _ in 0..<directory.count {
            var metadata = AGYZipEntry()
            guard agy_zip_entry(bytes.baseAddress, bytes.count, cursor,
                                directory.start, directory.end, &metadata) == 1 else {
                throw ArchiveError.invalid
            }
            cursor = metadata.next
            let end = metadata.name_start + metadata.name_len
            let name = String(decoding: bytes[metadata.name_start..<end], as: UTF8.self)
            guard name.hasPrefix(stripPrefix) else { throw ArchiveError.invalid }
            let path = String(name.dropFirst(stripPrefix.count))
            if path.isEmpty { continue }
            let key = path.hasSuffix("/") ? String(path.dropLast()) : path
            guard paths.insert(key).inserted else { throw ArchiveError.invalid }
            entries.append(Entry(path: path, metadata: metadata))
        }
        guard cursor == directory.end else { throw ArchiveError.invalid }
        return entries
    }

    private static func extractFile(_ entry: Entry, from archive: UnsafeBufferPointer<UInt8>,
                                    output: UnsafeMutableBufferPointer<UInt8>, to target: URL) throws {
        let metadata = entry.metadata
        let input = UnsafeBufferPointer(rebasing:
            archive[metadata.data_start..<metadata.data_start + metadata.compressed_size])
        // Open the new file once. O_EXCL keeps the no-overwrite guarantee
        // while avoiding a separate existence check and reopen per entry.
        let descriptor: Int32 = target.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        }
        guard descriptor >= 0 else { throw ArchiveError.corruptEntry(entry.path) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var shouldClose = true
        defer { if shouldClose { try? file.close() } }

        var crc: UInt = 0
        var count = 0
        func write(_ bytes: UnsafeBufferPointer<UInt8>) throws {
            guard bytes.count <= metadata.uncompressed_size - count else {
                throw ArchiveError.corruptEntry(entry.path)
            }
            guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
            crc = crc32(crc, base, UInt32(bytes.count))
            try file.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base),
                                            count: bytes.count, deallocator: .none))
            count += bytes.count
        }

        if metadata.method == 0 {
            for start in stride(from: 0, to: input.count, by: chunkSize) {
                try write(UnsafeBufferPointer(rebasing: input[start..<min(start + chunkSize, input.count)]))
            }
        } else {
            guard let src = input.baseAddress, !input.isEmpty, let dst = output.baseAddress else {
                throw ArchiveError.corruptEntry(entry.path)
            }
            var stream = compression_stream(dst_ptr: dst, dst_size: 0, src_ptr: src, src_size: 0, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                throw ArchiveError.corruptEntry(entry.path)
            }
            defer { compression_stream_destroy(&stream) }
            stream.src_ptr = src
            stream.src_size = input.count
            while true {
                let remaining = stream.src_size
                stream.dst_ptr = dst
                stream.dst_size = output.count
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = output.count - stream.dst_size
                try write(UnsafeBufferPointer(start: dst, count: produced))
                if status == COMPRESSION_STATUS_END && stream.src_size == 0 { break }
                guard status == COMPRESSION_STATUS_OK, produced > 0 || stream.src_size < remaining else {
                    throw ArchiveError.corruptEntry(entry.path)
                }
            }
        }
        guard count == metadata.uncompressed_size, crc == UInt(metadata.crc) else {
            throw ArchiveError.corruptEntry(entry.path)
        }
        try file.close()
        shouldClose = false
    }
}

//
//  SegmentedDownloader.swift
//  Antigravity for iOS — Multi-connection HTTP Range downloader with live byte progress & speed
//

import Foundation
import Darwin

struct DownloadProgressSnapshot: Sendable {
    let downloadedBytes: Int64
    let totalBytes: Int64
    let bytesPerSecond: Double
    let activeThreads: Int

    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
    }
}

enum SegmentedDownloadError: LocalizedError {
    case httpStatus(Int)
    case fileOpenFailed(Int32)
    case fileResizeFailed(Int32)
    case writeFailed(Int32)
    case cancelled

    var isCancelled: Bool {
        if case .cancelled = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "HTTP \(code)"
        case .fileOpenFailed(let e): return "Failed to open destination file (errno \(e))"
        case .fileResizeFailed(let e): return "Failed to allocate destination file (errno \(e))"
        case .writeFailed(let e): return "Disk write failed (errno \(e))"
        case .cancelled: return AppLocalized("Download cancelled")
        }
    }
}

/// Downloads a file using multiple independent TCP/TLS `URLSession` connections via HTTP Range
/// requests and writes each chunk directly to its final offset with POSIX `pwrite` (zero merge copy,
/// minimal RAM). Automatically falls back to streaming single-connection download if Range is unsupported.
enum SegmentedDownloader {
    static let defaultThreadCount = 8
    private static let minChunkBytes: Int64 = 2 * 1024 * 1024 // 2 MB minimum per segment
    private static let maxRetriesPerChunk = 4

    static func download(
        from url: URL,
        to destinationURL: URL,
        threads: Int = defaultThreadCount,
        onProgress: @escaping @Sendable (DownloadProgressSnapshot) -> Void
    ) async throws {
        try Task.checkCancellation()

        // 1. Probe content length and HTTP Range support
        let probe = try await probeRemoteFile(url: url)
        let effectiveThreads: Int
        if probe.supportsRange && probe.totalBytes >= minChunkBytes * 2 {
            let maxBySize = Int(probe.totalBytes / minChunkBytes)
            effectiveThreads = max(1, min(threads, maxBySize))
        } else {
            effectiveThreads = 1
        }

        // 2. Create destination file and obtain POSIX fd for lock-free concurrent pwrite()
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil),
              let fileHandle = try? FileHandle(forUpdating: destinationURL) else {
            throw SegmentedDownloadError.fileOpenFailed(errno)
        }
        let fd = fileHandle.fileDescriptor

        var succeeded = false
        defer {
            try? fileHandle.close()
            if !succeeded {
                try? fm.removeItem(at: destinationURL)
            }
        }

        if probe.totalBytes > 0 {
            guard Darwin.ftruncate(fd, off_t(probe.totalBytes)) == 0 else {
                throw SegmentedDownloadError.fileResizeFailed(errno)
            }
        }

        let aggregator = ProgressAggregator(
            totalBytes: probe.totalBytes,
            activeThreads: effectiveThreads,
            onProgress: onProgress
        )
        aggregator.emitNow()

        if effectiveThreads == 1 {
            try await downloadSingleStream(
                url: url,
                fd: fd,
                expectedTotal: probe.totalBytes,
                aggregator: aggregator
            )
        } else {
            // 3. Partition into disjoint byte ranges and download concurrently on independent URLSessions
            let total = probe.totalBytes
            let chunkSize = total / Int64(effectiveThreads)
            var ranges: [(Int64, Int64)] = []
            for i in 0..<effectiveThreads {
                let start = Int64(i) * chunkSize
                let end = (i == effectiveThreads - 1) ? (total - 1) : (start + chunkSize - 1)
                ranges.append((start, end))
            }

            try await withThrowingTaskGroup(of: Void.self) { group in
                for (start, end) in ranges {
                    group.addTask {
                        try await downloadChunkWithRetry(
                            url: url,
                            fd: fd,
                            rangeStart: start,
                            rangeEnd: end,
                            aggregator: aggregator
                        )
                    }
                }
                do {
                    try await group.waitForAll()
                } catch {
                    group.cancelAll()
                    throw error
                }
            }
        }

        aggregator.emitNow(force: true)
        succeeded = true
    }

    // MARK: - Probe

    private struct ProbeResult {
        let totalBytes: Int64
        let supportsRange: Bool
    }

    private static func probeRemoteFile(url: URL) async throws -> ProbeResult {
        let cfg = makeWorkerSessionConfiguration()
        cfg.timeoutIntervalForRequest = 25
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        // First try lightweight HEAD
        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        headReq.cachePolicy = .reloadIgnoringLocalCacheData
        if let (_, resp) = try? await session.data(for: headReq),
           let http = resp as? HTTPURLResponse,
           (200...299).contains(http.statusCode) {
            let contentLength = http.expectedContentLength > 0
                ? http.expectedContentLength
                : Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? -1
            let acceptRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased()
            if contentLength > 0 && acceptRanges.contains("bytes") {
                return ProbeResult(totalBytes: contentLength, supportsRange: true)
            }
            if contentLength > 0 && acceptRanges == "none" {
                return ProbeResult(totalBytes: contentLength, supportsRange: false)
            }
        }

        try Task.checkCancellation()

        // Fallback: 1-byte Range probe (works even when CDNs omit Accept-Ranges on HEAD)
        var rangeReq = URLRequest(url: url)
        rangeReq.httpMethod = "GET"
        rangeReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        rangeReq.cachePolicy = .reloadIgnoringLocalCacheData
        let (_, resp) = try await session.data(for: rangeReq)
        guard let http = resp as? HTTPURLResponse else {
            return ProbeResult(totalBytes: -1, supportsRange: false)
        }
        if http.statusCode == 206,
           let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slashIdx = contentRange.lastIndex(of: "/"),
           let total = Int64(contentRange[contentRange.index(after: slashIdx)...]) {
            return ProbeResult(totalBytes: total, supportsRange: true)
        }
        if (200...299).contains(http.statusCode) {
            let total = http.expectedContentLength > 0
                ? http.expectedContentLength
                : Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? -1
            return ProbeResult(totalBytes: total, supportsRange: false)
        }
        throw SegmentedDownloadError.httpStatus(http.statusCode)
    }

    // MARK: - Chunk Worker (Independent TCP/TLS URLSession)

    private struct ChunkOutcome {
        let written: Int64
        let error: Error?
    }

    private static func downloadChunkWithRetry(
        url: URL,
        fd: Int32,
        rangeStart: Int64,
        rangeEnd: Int64,
        aggregator: ProgressAggregator
    ) async throws {
        var currentOffset = rangeStart
        var attempt = 0

        while currentOffset <= rangeEnd {
            try Task.checkCancellation()
            let outcome = await runSingleRangeRequest(
                url: url,
                fd: fd,
                startOffset: currentOffset,
                endOffset: rangeEnd,
                expectPartial: true,
                aggregator: aggregator
            )
            currentOffset += outcome.written

            if let err = outcome.error {
                if Task.isCancelled
                    || (err as? SegmentedDownloadError)?.isCancelled == true
                    || (err as? URLError)?.code == .cancelled {
                    throw SegmentedDownloadError.cancelled
                }
                attempt += 1
                if attempt > maxRetriesPerChunk {
                    throw err
                }
                try await Task.sleep(nanoseconds: UInt64(min(attempt, 4)) * 750_000_000)
            } else if currentOffset <= rangeEnd {
                // Server closed stream early; resume remaining range
                attempt += 1
                if attempt > maxRetriesPerChunk {
                    throw URLError(.networkConnectionLost)
                }
                try await Task.sleep(nanoseconds: UInt64(attempt) * 500_000_000)
            }
        }
    }

    private static func downloadSingleStream(
        url: URL,
        fd: Int32,
        expectedTotal: Int64,
        aggregator: ProgressAggregator
    ) async throws {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let outcome = await runSingleRangeRequest(
                url: url,
                fd: fd,
                startOffset: 0,
                endOffset: expectedTotal > 0 ? expectedTotal - 1 : -1,
                expectPartial: false,
                aggregator: aggregator
            )
            if let err = outcome.error {
                if Task.isCancelled
                    || (err as? SegmentedDownloadError)?.isCancelled == true
                    || (err as? URLError)?.code == .cancelled {
                    throw SegmentedDownloadError.cancelled
                }
                attempt += 1
                if attempt > 2 { throw err }
                aggregator.resetForRetry()
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } else {
                return
            }
        }
    }

    private static func makeWorkerSessionConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 600
        cfg.httpMaximumConnectionsPerHost = 1
        return cfg
    }

    private static func runSingleRangeRequest(
        url: URL,
        fd: Int32,
        startOffset: Int64,
        endOffset: Int64,
        expectPartial: Bool,
        aggregator: ProgressAggregator
    ) async -> ChunkOutcome {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if expectPartial && endOffset >= startOffset {
            request.setValue("bytes=\(startOffset)-\(endOffset)", forHTTPHeaderField: "Range")
        }

        let delegate = ChunkWriteDelegate(
            fd: fd,
            startOffset: startOffset,
            expectPartial: expectPartial,
            aggregator: aggregator
        )
        let cfg = makeWorkerSessionConfiguration()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated

        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: queue)
        let task = session.dataTask(with: request)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<ChunkOutcome, Never>) in
                delegate.start(task: task, session: session) { written, err in
                    cont.resume(returning: ChunkOutcome(written: written, error: err))
                }
            }
        } onCancel: {
            delegate.cancel()
        }
    }
}

// MARK: - Streaming pwrite Delegate

private final class ChunkWriteDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let fd: Int32
    private var writeOffset: Int64
    private var bytesWritten: Int64 = 0
    private let expectPartial: Bool
    private let aggregator: ProgressAggregator
    private var writeError: Error?

    private let stateLock = NSLock()
    private var finished = false
    private var cancelledBeforeStart = false
    private var activeTask: URLSessionDataTask?
    private var activeSession: URLSession?
    private var onFinish: ((Int64, Error?) -> Void)?

    init(fd: Int32, startOffset: Int64, expectPartial: Bool, aggregator: ProgressAggregator) {
        self.fd = fd
        self.writeOffset = startOffset
        self.expectPartial = expectPartial
        self.aggregator = aggregator
    }

    func start(
        task: URLSessionDataTask,
        session: URLSession,
        onFinish: @escaping (Int64, Error?) -> Void
    ) {
        stateLock.lock()
        if cancelledBeforeStart || Task.isCancelled {
            finished = true
            stateLock.unlock()
            session.invalidateAndCancel()
            onFinish(0, SegmentedDownloadError.cancelled)
            return
        }
        self.activeTask = task
        self.activeSession = session
        self.onFinish = onFinish
        stateLock.unlock()
        task.resume()
    }

    func cancel() {
        stateLock.lock()
        cancelledBeforeStart = true
        let task = activeTask
        let session = activeSession
        stateLock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            let expectedOK = expectPartial
                ? (http.statusCode == 206)
                : (200...299).contains(http.statusCode)
            if !expectedOK {
                writeError = SegmentedDownloadError.httpStatus(http.statusCode)
                completionHandler(.cancel)
                return
            }
            if !expectPartial && http.expectedContentLength > 0 {
                aggregator.updateTotalIfUnknown(http.expectedContentLength)
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard writeError == nil, !data.isEmpty else { return }
        let count = data.count
        var writtenInPacket = 0

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while writtenInPacket < count {
                let ptr = base.advanced(by: writtenInPacket)
                let rem = count - writtenInPacket
                let n = Darwin.pwrite(fd, ptr, rem, off_t(writeOffset))
                if n < 0 {
                    if errno == EINTR { continue }
                    writeError = SegmentedDownloadError.writeFailed(errno)
                    dataTask.cancel()
                    return
                }
                if n == 0 {
                    writeError = SegmentedDownloadError.writeFailed(EIO)
                    dataTask.cancel()
                    return
                }
                writtenInPacket += n
                writeOffset += Int64(n)
            }
        }

        if writtenInPacket > 0 {
            bytesWritten += Int64(writtenInPacket)
            aggregator.addBytes(Int64(writtenInPacket))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        stateLock.lock()
        guard !finished else {
            stateLock.unlock()
            return
        }
        finished = true
        let cb = onFinish
        let s = activeSession
        onFinish = nil
        activeTask = nil
        activeSession = nil
        stateLock.unlock()

        s?.finishTasksAndInvalidate()

        if let writeError {
            cb?(bytesWritten, writeError)
        } else if let error {
            if (error as? URLError)?.code == .cancelled {
                cb?(bytesWritten, SegmentedDownloadError.cancelled)
            } else {
                cb?(bytesWritten, error)
            }
        } else {
            cb?(bytesWritten, nil)
        }
    }
}

// MARK: - Thread-Safe Speed & Progress Aggregator

private final class ProgressAggregator: @unchecked Sendable {
    private let lock = NSLock()
    private var totalBytes: Int64
    private var downloadedBytes: Int64 = 0
    private let activeThreads: Int
    private var samples: [(CFAbsoluteTime, Int64)] = []
    private var lastEmitTime: CFAbsoluteTime = 0
    private let onProgress: @Sendable (DownloadProgressSnapshot) -> Void

    init(totalBytes: Int64, activeThreads: Int, onProgress: @escaping @Sendable (DownloadProgressSnapshot) -> Void) {
        self.totalBytes = totalBytes
        self.activeThreads = activeThreads
        self.onProgress = onProgress
        self.samples.append((CFAbsoluteTimeGetCurrent(), 0))
    }

    func updateTotalIfUnknown(_ total: Int64) {
        lock.lock()
        if totalBytes <= 0 && total > 0 {
            totalBytes = total
        }
        lock.unlock()
    }

    func resetForRetry() {
        lock.lock()
        downloadedBytes = 0
        samples = [(CFAbsoluteTimeGetCurrent(), 0)]
        lock.unlock()
    }

    func addBytes(_ delta: Int64) {
        let now = CFAbsoluteTimeGetCurrent()
        var snapshotToEmit: DownloadProgressSnapshot?

        lock.lock()
        downloadedBytes += delta
        if now - lastEmitTime >= 0.08 {
            lastEmitTime = now
            snapshotToEmit = makeSnapshotLocked(now: now)
        }
        lock.unlock()

        if let snap = snapshotToEmit {
            onProgress(snap)
        }
    }

    func emitNow(force: Bool = false) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if force { lastEmitTime = now }
        let snap = makeSnapshotLocked(now: now)
        lock.unlock()
        onProgress(snap)
    }

    private func makeSnapshotLocked(now: CFAbsoluteTime) -> DownloadProgressSnapshot {
        samples.append((now, downloadedBytes))
        let windowCutoff = now - 2.0
        while samples.count > 2, samples[1].0 < windowCutoff {
            samples.removeFirst()
        }
        let speed: Double
        if let first = samples.first, now - first.0 > 0.05 {
            speed = Double(downloadedBytes - first.1) / (now - first.0)
        } else {
            speed = 0
        }
        return DownloadProgressSnapshot(
            downloadedBytes: downloadedBytes,
            totalBytes: totalBytes,
            bytesPerSecond: max(0, speed),
            activeThreads: activeThreads
        )
    }
}

//
//  AppLogger.swift
//  Antigravity for iOS
//

import Foundation
import Combine
import os

struct AppLogEntry: Identifiable, Hashable {
    let id = UUID()
    let timestamp: Date
    let level: String
    let category: String
    let message: String
}

final class LogStore: ObservableObject {
    static let shared = LogStore()
    @Published private(set) var entries: [AppLogEntry] = []
    private let maxEntries = 800
    private let queue = DispatchQueue(label: "io.github.jayvoidba.antigravity.logstore")

    func append(level: String, category: String, message: String) {
        let entry = AppLogEntry(timestamp: Date(), level: level, category: category, message: message)
        queue.async {
            DispatchQueue.main.async {
                self.entries.append(entry)
                if self.entries.count > self.maxEntries {
                    self.entries.removeFirst(self.entries.count - self.maxEntries)
                }
            }
        }
    }

    func clear() {
        DispatchQueue.main.async { self.entries.removeAll() }
    }

    func exportText() -> String {
        let fmt = ISO8601DateFormatter()
        return entries.map { "[\(fmt.string(from: $0.timestamp))] [\($0.level)] [\($0.category)] \($0.message)" }
            .joined(separator: "\n")
    }
}

struct AppLogger {
    private let category: String
    private let logger: Logger

    init(category: String) {
        self.category = category
        self.logger = Logger(subsystem: "io.github.jayvoidba.antigravity", category: category)
    }

    func debug(_ msg: String) {
        logger.debug("\(msg, privacy: .public)")
        LogStore.shared.append(level: "DEBUG", category: category, message: msg)
    }

    func info(_ msg: String) {
        logger.info("\(msg, privacy: .public)")
        LogStore.shared.append(level: "INFO", category: category, message: msg)
    }

    func warning(_ msg: String) {
        logger.warning("\(msg, privacy: .public)")
        LogStore.shared.append(level: "WARN", category: category, message: msg)
    }

    func error(_ msg: String) {
        logger.error("\(msg, privacy: .public)")
        LogStore.shared.append(level: "ERROR", category: category, message: msg)
    }
}

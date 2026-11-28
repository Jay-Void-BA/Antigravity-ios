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

/// Lightweight localization helper (returns English/Chinese based on user preference or system).
func AppLocalized(_ key: String) -> String {
    let lang = UserDefaults.standard.string(forKey: "appLanguage") ?? "system"
    let useChinese: Bool
    if lang == "zh-Hans" {
        useChinese = true
    } else if lang == "en" {
        useChinese = false
    } else {
        useChinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    }
    guard useChinese else { return key }
    return zhStrings[key] ?? key
}

private let zhStrings: [String: String] = [
    "Hide": "隐藏",
    "Show": "键盘",
    "Paste": "粘贴",
    "Files": "文件",
    "Rootfs": "容器",
    "Settings": "设置",
    "Done": "完成",
    "Cancel": "取消",
    "Delete": "删除",
    "New Chat": "新对话",
    "Search": "搜索",
    "Terminal": "终端",
    "No Conversation Selected": "未选择对话",
    "Select a conversation or start a new one": "选择一个对话或开启新会话",
    "Alpine Linux Terminal": "Alpine Linux 终端",
    "Rootfs Management": "Linux 容器管理",
    "Antigravity Account": "Antigravity 账号",
    "Antigravity Runtime": "Antigravity 运行时",
    "MCP Integrations": "MCP 服务集成",
    "Skills & Rules": "Skills 与规则",
    "Environment Variables": "环境变量",
    "Mounted Folders": "外部目录挂载",
    "Appearance": "外观与语言",
    "Logs & Diagnostics": "日志与诊断",
    "About Antigravity iOS": "关于 Antigravity iOS",
    "Allow": "允许",
    "Deny": "拒绝",
]

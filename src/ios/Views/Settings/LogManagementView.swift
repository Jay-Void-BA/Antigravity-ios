//
//  LogManagementView.swift
//  Antigravity for iOS — Live iSH-ARM64 resource telemetry & log viewer
//

import SwiftUI

struct LogManagementView: View {
    @ObservedObject private var logStore = LogStore.shared
    @State private var guestProcs: Int32 = 0
    @State private var guestAnonBytes: Int64 = 0
    @State private var govStatus: [String: Any] = [:]
    @State private var filterText = ""

    private var filteredEntries: [AppLogEntry] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let reversed = logStore.entries.reversed()
        guard !q.isEmpty else { return Array(reversed) }
        return reversed.filter {
            $0.message.lowercased().contains(q) || $0.category.lowercased().contains(q) || $0.level.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            Section("iSH-ARM64 Diagnostics") {
                LabeledContent("Kernel", value: ISHKernel.shared.isBooted ? "Booted" : "Stopped")
                LabeledContent("Guest Processes", value: guestProcs >= 0 ? "\(guestProcs)" : "Busy")
                LabeledContent("Guest Anon RAM", value: ByteCountFormatter.string(fromByteCount: guestAnonBytes, countStyle: .memory))
                LabeledContent("Executor", value: ISHShellExecutor.leakGuardStatus())
                if let zone = govStatus["zone"] as? String, let running = govStatus["running"] as? Bool {
                    LabeledContent("BG CPU Governor", value: running ? zone : "Idle")
                }
                LabeledContent(
                    "Background Keep-Alive",
                    value: AppSettings.shared.backgroundKeepAliveEnabled
                        ? (BackgroundKeepAliveManager.shared.isKeepingAlive ? AppLocalized("Active") : AppLocalized("Standby"))
                        : AppLocalized("Off")
                )
                Button("Refresh Telemetry") { refreshStats() }
            }

            Section("Application Logs (\(filteredEntries.count))") {
                ForEach(filteredEntries.prefix(200)) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(entry.level)
                                .font(.caption2.bold().monospaced())
                                .foregroundStyle(colorForLevel(entry.level))
                            Text(entry.category)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        Text(entry.message)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .searchable(text: $filterText, prompt: "Filter logs")
        .navigationTitle(AppLocalized("Logs & Diagnostics"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = logStore.exportText()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                Button(role: .destructive) {
                    logStore.clear()
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
        .onAppear { refreshStats() }
    }

    private func refreshStats() {
        var procs: Int32 = 0
        var anon: Int64 = 0
        ISHKernel.shared.getGuestProcessCount(&procs, anonBytes: &anon)
        guestProcs = procs
        guestAnonBytes = anon
        govStatus = ISHKernel.shared.backgroundCPUGovernorStatus()
    }

    private func colorForLevel(_ level: String) -> Color {
        switch level {
        case "ERROR": return .red
        case "WARN": return .orange
        case "INFO": return .blue
        default: return .secondary
        }
    }
}

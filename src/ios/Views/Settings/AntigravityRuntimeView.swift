//
//  AntigravityRuntimeView.swift
//  Antigravity for iOS — Manage local `agy` CLI version, official manifest updates, transport, and workspace
//

import SwiftUI

struct AntigravityRuntimeView: View {
    @ObservedObject private var manager = AntigravityManager.shared
    @ObservedObject private var acp = AntigravityACPClient.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var statusMessage: String?
    @State private var isChecking = false

    var body: some View {
        List {
            Section("Antigravity CLI (linux_arm64_musl)") {
                LabeledContent("Installed Version", value: manager.installedAgyVersion)
                if let latest = manager.latestAgyManifest {
                    LabeledContent("Latest Release", value: latest.version)
                }
                LabeledContent("ACP Engine", value: acp.isConnected ? "Connected" : "Idle")

                Button {
                    Task {
                        isChecking = true
                        defer { isChecking = false }
                        do {
                            let m = try await manager.checkLatestAgyVersion()
                            statusMessage = "Latest official release: v\(m.version)"
                        } catch {
                            statusMessage = "Check failed: \(error.localizedDescription)"
                        }
                    }
                } label: {
                    HStack {
                        Text("Check for Updates")
                        Spacer()
                        if isChecking { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(isChecking || manager.isUpdatingAgy)

                Button {
                    Task {
                        do {
                            try await manager.installOrUpdateAgy()
                            statusMessage = manager.updateProgressText
                        } catch {
                            statusMessage = "Update failed: \(error.localizedDescription)"
                        }
                    }
                } label: {
                    HStack {
                        Text(manager.isAgyBinaryPresent ? "Download & Update Antigravity CLI" : "Download & Install Antigravity CLI")
                        Spacer()
                        if manager.isUpdatingAgy { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(manager.isUpdatingAgy)

                if manager.isUpdatingAgy && !manager.updateProgressText.isEmpty {
                    Text(manager.updateProgressText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let status = statusMessage {
                    Text(status).font(.caption).foregroundStyle(.blue)
                }
            }

            Section {
                Picker("Protocol Engine", selection: Binding(
                    get: { settings.engineTransport },
                    set: { settings.engineTransport = $0 }
                )) {
                    ForEach(EngineTransportMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            } header: {
                Text("Transport Mode")
            } footer: {
                Text(settings.engineTransport.description)
            }

            Section("Workspace & Permissions") {
                HStack {
                    Text("Default Workspace")
                    Spacer()
                    TextField("/root/workspace", text: $settings.defaultWorkspace)
                        .multilineTextAlignment(.trailing)
                        .font(.system(.subheadline, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Toggle("Skip Tool Permission Prompts", isOn: $settings.autoSkipPermissions)
                    .onChange(of: settings.autoSkipPermissions) { _ in
                        acp.stop()
                    }
            }

            Section {
                Button("Restart Local ACP Server", role: .destructive) {
                    acp.stop()
                    statusMessage = "Local ACP process stopped. Next prompt will restart it."
                }
            }
        }
        .navigationTitle(AppLocalized("Antigravity Runtime"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { manager.refreshLocalStatus() }
    }
}

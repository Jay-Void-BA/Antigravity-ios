//
//  AntigravityRuntimeView.swift
//  Antigravity for iOS — Manage local `agy` CLI multi-threaded installation/updates, transport, and workspace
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
            Section {
                LabeledContent("Installed Version", value: manager.installedAgyVersion)
                if let latest = manager.latestAgyManifest {
                    LabeledContent("Latest Release", value: latest.version)
                }
                LabeledContent("ACP Engine", value: acp.isConnected ? AppLocalized("Connected") : AppLocalized("Idle"))

                Button {
                    Task {
                        isChecking = true
                        defer { isChecking = false }
                        do {
                            let m = try await manager.checkLatestAgyVersion()
                            statusMessage = AppLocalized("Latest official release: v%@", m.version)
                        } catch {
                            statusMessage = AppLocalized("Check failed: %@", error.localizedDescription)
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

                if manager.isUpdatingAgy {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(manager.updateProgressText)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int(manager.updateProgress * 100))%")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.blue)
                        }

                        ProgressView(value: manager.updateProgress, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(.blue)

                        HStack {
                            if !manager.formattedDownloadMetrics.isEmpty {
                                Text(manager.formattedDownloadMetrics)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Cancel", role: .destructive) {
                                manager.cancelAgyUpdate()
                            }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Button {
                        statusMessage = nil
                        manager.startInstallOrUpdateAgy()
                    } label: {
                        HStack {
                            Text(manager.isAgyBinaryPresent
                                 ? AppLocalized("Download & Update Antigravity CLI")
                                 : AppLocalized("Download & Install Antigravity CLI"))
                            Spacer()
                            Image(systemName: "arrow.down.circle")
                                .foregroundStyle(.blue)
                        }
                    }
                }

                if let err = manager.updateErrorMessage {
                    Text(err).font(.caption).foregroundStyle(.red)
                } else if !manager.isUpdatingAgy && !manager.updateProgressText.isEmpty {
                    Text(manager.updateProgressText).font(.caption).foregroundStyle(.green)
                }

                if let status = statusMessage {
                    Text(status).font(.caption).foregroundStyle(.blue)
                }

                Link(destination: URL(string: "https://antigravity.google/terms")!) {
                    Label("Google Antigravity Terms of Service", systemImage: "safari")
                        .font(.footnote)
                }
            } header: {
                Text("Antigravity CLI (linux_arm64_musl)")
            } footer: {
                Text("Downloads the unmodified official Google Antigravity CLI directly onto your device using 8 parallel connections with SHA-512 verification. Use is subject to Google Antigravity Terms of Service.")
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

                Toggle("Auto-Allow Permissions", isOn: $settings.autoSkipPermissions)
                    .onChange(of: settings.autoSkipPermissions) { enabled in
                        if enabled {
                            acp.approvePendingPermissions()
                        }
                    }
            }

            Section {
                Button("Restart Local ACP Server", role: .destructive) {
                    acp.stop()
                    statusMessage = AppLocalized("Local ACP process stopped. Next prompt will restart it.")
                }
            }
        }
        .navigationTitle(AppLocalized("Antigravity Runtime"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { manager.refreshLocalStatus() }
    }
}

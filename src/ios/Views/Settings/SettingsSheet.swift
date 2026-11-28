//
//  SettingsSheet.swift
//  Antigravity for iOS — OpenMinis-inspired Settings screen with circular SF Symbol badges
//

import SwiftUI

struct SettingsSheet: View {
    @Binding var showTerminal: Bool
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var manager = AntigravityManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Antigravity") {
                    NavigationLink {
                        AuthSettingsView()
                    } label: {
                        HStack {
                            settingsIcon("person.badge.key.fill", color: .indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppLocalized("Antigravity Account"))
                                Text(manager.authStatusLabel)
                                    .font(.caption)
                                    .foregroundStyle(manager.isAuthenticated ? .green : .orange)
                            }
                        }
                    }

                    NavigationLink {
                        AntigravityRuntimeView()
                    } label: {
                        HStack {
                            settingsIcon("sparkles", color: .blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppLocalized("Antigravity Runtime"))
                                Text("agy \(manager.installedAgyVersion) · \(settings.engineTransport.rawValue.uppercased())")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("Linux Container (iSH-ARM64)") {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            showTerminal = true
                        }
                    } label: {
                        HStack {
                            settingsIcon("terminal.fill", color: .green)
                            Text(AppLocalized("Alpine Linux Terminal"))
                                .foregroundStyle(.primary)
                        }
                    }

                    NavigationLink {
                        RootfsManagementView()
                    } label: {
                        HStack {
                            settingsIcon("shippingbox.fill", color: .orange)
                            Text(AppLocalized("Rootfs Management"))
                        }
                    }

                    NavigationLink {
                        FileBrowserView(rootPath: RootfsManager.shared.dataPath, rootLabel: "/")
                    } label: {
                        HStack {
                            settingsIcon("folder.fill", color: .blue)
                            Text("Linux File Browser")
                        }
                    }

                    NavigationLink {
                        MountedFoldersView()
                    } label: {
                        HStack {
                            settingsIcon("externaldrive.badge.plus", color: .teal)
                            Text(AppLocalized("Mounted Folders"))
                        }
                    }
                }

                Section("Agent Customizations") {
                    NavigationLink {
                        SkillsManagementView()
                    } label: {
                        HStack {
                            settingsIcon("puzzlepiece.extension.fill", color: .purple)
                            Text(AppLocalized("Skills & Rules"))
                        }
                    }

                    NavigationLink {
                        MCPIntegrationsView()
                    } label: {
                        HStack {
                            settingsIcon("square.stack.3d.up.fill", color: .cyan)
                            Text(AppLocalized("MCP Integrations"))
                        }
                    }

                    NavigationLink {
                        EnvironmentVariablesView()
                    } label: {
                        HStack {
                            settingsIcon("list.bullet.rectangle", color: .mint)
                            Text(AppLocalized("Environment Variables"))
                        }
                    }
                }

                Section("Preferences & Diagnostics") {
                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        HStack {
                            settingsIcon("paintbrush.fill", color: .pink)
                            Text(AppLocalized("Appearance"))
                        }
                    }

                    NavigationLink {
                        LogManagementView()
                    } label: {
                        HStack {
                            settingsIcon("doc.text.magnifyingglass", color: .gray)
                            Text(AppLocalized("Logs & Diagnostics"))
                        }
                    }

                    NavigationLink {
                        AboutView()
                    } label: {
                        HStack {
                            settingsIcon("info", color: .indigo)
                            Text(AppLocalized("About Antigravity iOS"))
                        }
                    }
                }
            }
            .navigationTitle(AppLocalized("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(AppLocalized("Done")) { dismiss() }
                }
            }
        }
        .preferredColorScheme(settings.preferredColorScheme)
        .tint(settings.accentChoice.color)
    }

    private func settingsIcon(_ systemName: String, color: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(color, in: Circle())
    }
}

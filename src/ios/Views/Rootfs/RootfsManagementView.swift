//
//  RootfsManagementView.swift
//  Antigravity for iOS — Alpine Linux aarch64 Rootfs management (adapted from OpenMinis, GPL-3.0)
//

import SwiftUI

struct RootfsManagementView: View {
    @StateObject private var viewModel = RootfsManagementViewModel()
    @State private var showFileBrowser = false

    var body: some View {
        List {
            Section("Status") {
                HStack {
                    Text("Linux Rootfs")
                    Spacer()
                    Text(viewModel.isInstalled ? "Installed (aarch64)" : "Not Installed")
                        .foregroundStyle(.secondary)
                    Image(systemName: viewModel.isInstalled ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(viewModel.isInstalled ? .green : .red)
                }

                HStack {
                    Text("iSH-ARM64 Kernel")
                    Spacer()
                    Text(ISHKernel.shared.isBooted ? "Running" : "Stopped")
                        .foregroundStyle(.secondary)
                    Circle()
                        .fill(ISHKernel.shared.isBooted ? Color.green : Color.gray)
                        .frame(width: 9, height: 9)
                }

                if viewModel.isInstalled {
                    HStack {
                        Text("Disk Size")
                        Spacer()
                        if viewModel.rootfsSize > 0 {
                            Text(viewModel.formattedSize).foregroundStyle(.secondary)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }

                    HStack {
                        Text("Path")
                        Spacer()
                        Text(viewModel.rootfsPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            if viewModel.isInstalled {
                Section("Explore & Package Mirrors") {
                    Button { showFileBrowser = true } label: {
                        Label {
                            Text("Browse Alpine Files (/)")
                        } icon: {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(.blue, in: Circle())
                        }
                    }

                    NavigationLink {
                        MirrorSpeedTestView()
                    } label: {
                        Label {
                            Text("APK / pip / npm Mirrors")
                        } icon: {
                            Image(systemName: "speedometer")
                                .font(.system(size: 10))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(.teal, in: Circle())
                        }
                    }
                }

                AOJITSettingsSection()
            }

            ContainerNetworkSection()

            Section("Actions") {
                if !viewModel.isInstalled {
                    Button { viewModel.install() } label: {
                        Label("Install Rootfs", systemImage: "arrow.down.circle.fill")
                    }
                    .disabled(viewModel.isProcessing)
                } else {
                    Button { viewModel.showResetConfirmation = true } label: {
                        Label {
                            Text("Reset Rootfs")
                        } icon: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(.orange, in: Circle())
                        }
                    }
                    .disabled(viewModel.isProcessing)

                    Button { viewModel.showResetWithBackupConfirmation = true } label: {
                        Label {
                            Text("Reset & Backup /root")
                        } icon: {
                            Image(systemName: "archivebox.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(.indigo, in: Circle())
                        }
                    }
                    .disabled(viewModel.isProcessing)
                }

                if viewModel.hasBackup {
                    Button { viewModel.restoreBackup() } label: {
                        Label("Restore /root Backup", systemImage: "arrow.up.circle.fill")
                    }
                    .disabled(viewModel.isProcessing || !viewModel.isInstalled)
                }
            }

            if viewModel.isProcessing {
                Section {
                    HStack {
                        ProgressView()
                        Text(viewModel.statusMessage).foregroundStyle(.secondary)
                    }
                }
            }

            if let message = viewModel.resultMessage {
                Section {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(viewModel.lastOperationSuccess ? .green : .red)
                }
            }
        }
        .navigationTitle(AppLocalized("Rootfs Management"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { viewModel.refresh() }
        .alert("Reset Rootfs?", isPresented: $viewModel.showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { viewModel.resetRootfs(keepUserData: false) }
        } message: {
            Text("This deletes the entire Alpine Linux container. Restart the app afterwards to reinstall cleanly.")
        }
        .alert("Reset & Backup /root?", isPresented: $viewModel.showResetWithBackupConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset & Backup", role: .destructive) { viewModel.resetRootfs(keepUserData: true) }
        } message: {
            Text("Backs up /root (including workspace & Antigravity settings) before resetting Alpine Linux.")
        }
        .sheet(isPresented: $showFileBrowser) {
            NavigationStack {
                FileBrowserView(rootPath: RootfsManager.shared.dataPath, rootLabel: "/")
            }
        }
    }
}

final class RootfsManagementViewModel: ObservableObject {
    @Published var isInstalled = false
    @Published var isProcessing = false
    @Published var statusMessage = ""
    @Published var resultMessage: String?
    @Published var lastOperationSuccess = false
    @Published var rootfsSize: Int64 = 0
    @Published var hasBackup = false
    @Published var showResetConfirmation = false
    @Published var showResetWithBackupConfirmation = false

    private var backupURL: URL?

    var rootfsPath: String { RootfsManager.shared.rootfsPath.path }
    var formattedSize: String { ByteCountFormatter.string(fromByteCount: rootfsSize, countStyle: .file) }

    func refresh() {
        isInstalled = RootfsManager.shared.isInstalled
        if isInstalled {
            DispatchQueue.global(qos: .utility).async {
                let size = (try? RootfsManager.shared.getRootfsSize()) ?? 0
                DispatchQueue.main.async { self.rootfsSize = size }
            }
        }
    }

    func install() {
        isProcessing = true
        statusMessage = AppLocalized("Installing Alpine Linux aarch64...")
        resultMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try RootfsManager.shared.installIfNeeded()
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.resultMessage = AppLocalized("Rootfs installed successfully.")
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = AppLocalized("Install failed: %@", error.localizedDescription)
                }
            }
        }
    }

    func resetRootfs(keepUserData: Bool) {
        isProcessing = true
        statusMessage = keepUserData ? AppLocalized("Backing up /root and resetting...") : AppLocalized("Resetting rootfs...")
        resultMessage = nil
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let backup = try RootfsManager.shared.reset(keepUserData: keepUserData)
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.backupURL = backup
                    self.hasBackup = backup != nil
                    self.resultMessage = keepUserData
                        ? AppLocalized("Rootfs reset with /root backed up. Restart the app to reinstall.")
                        : AppLocalized("Rootfs reset complete. Restart the app to reinstall.")
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = AppLocalized("Reset failed: %@", error.localizedDescription)
                }
            }
        }
    }

    func restoreBackup() {
        guard let url = backupURL else { return }
        isProcessing = true
        statusMessage = AppLocalized("Restoring /root...")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try RootfsManager.shared.restoreUserData(from: url)
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.resultMessage = AppLocalized("User data restored successfully.")
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = AppLocalized("Restore failed: %@", error.localizedDescription)
                }
            }
        }
    }
}

struct ContainerNetworkSection: View {
    @AppStorage(ContainerDnsSettings.modeKey) private var modeRaw = ContainerDnsSettings.Mode.auto.rawValue
    @AppStorage(ContainerDnsSettings.serversKey) private var savedServers = ""
    @State private var draft = ""
    @State private var inUse: [String] = []

    private var mode: ContainerDnsSettings.Mode { ContainerDnsSettings.Mode(rawValue: modeRaw) ?? .auto }
    private var parsed: ContainerDnsSettings.Parsed { ContainerDnsSettings.parse(draft) }

    var body: some View {
        Section {
            Picker("DNS Mode", selection: Binding(
                get: { mode },
                set: { modeRaw = $0.rawValue; apply() }
            )) {
                Text("Auto (System)").tag(ContainerDnsSettings.Mode.auto)
                Text("Custom").tag(ContainerDnsSettings.Mode.custom)
            }

            if mode == .custom {
                TextField("One IPv4/IPv6 address per line", text: $draft, axis: .vertical)
                    .lineLimit(2...5)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !parsed.invalid.isEmpty {
                    Text("Invalid IP: \(parsed.invalid.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.red)
                }
                Button("Save DNS Servers") {
                    savedServers = parsed.servers.joined(separator: "\n")
                    draft = savedServers
                    apply()
                }
                .disabled(!parsed.invalid.isEmpty || parsed.servers.isEmpty)
            }

            if !inUse.isEmpty {
                LabeledContent("Active DNS", value: inUse.joined(separator: ", "))
                    .font(.system(.footnote, design: .monospaced))
            }
        } header: {
            Text("Container Network")
        } footer: {
            Text("Auto follows iOS Wi-Fi / Cellular / VPN DNS automatically. Custom locks /etc/resolv.conf to your specified nameservers.")
        }
        .onAppear {
            draft = ContainerDnsSettings.parse(savedServers).servers.joined(separator: "\n")
            refreshInUse()
        }
    }

    private func apply() {
        ISHKernel.shared.refreshDns()
        refreshInUse()
    }

    private func refreshInUse() {
        guard let path = ISHKernel.shared.dnsHostPath,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        inUse = text.split(separator: "\n")
            .filter { $0.hasPrefix("nameserver ") }
            .map { String($0.dropFirst("nameserver ".count)) }
    }
}

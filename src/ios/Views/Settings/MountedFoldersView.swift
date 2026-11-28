//
//  MountedFoldersView.swift
//  Antigravity for iOS — Bind-mount external iOS Files folders into Alpine Linux
//

import SwiftUI
import UniformTypeIdentifiers

struct MountedFoldersView: View {
    @ObservedObject private var manager = AntigravityManager.shared
    @State private var showFolderPicker = false
    @State private var mountReadOnly = false
    @State private var errorMsg: String?

    var body: some View {
        List {
            Section {
                Toggle("Mount New Folders as Read-Only", isOn: $mountReadOnly)
                Button {
                    showFolderPicker = true
                } label: {
                    Label("Mount External Folder...", systemImage: "folder.badge.plus")
                }
            } footer: {
                Text("Mounted folders appear under `/var/antigravity/mounts/<name>` inside Alpine Linux and can be accessed directly by Antigravity and the terminal.")
            }

            if !manager.mountedFolders.isEmpty {
                Section("Active Mounts") {
                    ForEach(manager.mountedFolders) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(entry.name).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(entry.readOnly ? "RO" : "RW")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((entry.readOnly ? Color.orange : Color.green).opacity(0.16), in: Capsule())
                                    .foregroundStyle(entry.readOnly ? .orange : .green)
                            }
                            Text(entry.linuxPath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            manager.removeMountedFolder(manager.mountedFolders[idx])
                        }
                    }
                }
            }

            if let err = errorMsg {
                Section {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(AppLocalized("Mounted Folders"))
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    do {
                        try manager.addMountedFolder(url: url, readOnly: mountReadOnly)
                        errorMsg = nil
                    } catch {
                        errorMsg = error.localizedDescription
                    }
                }
            case .failure(let err):
                errorMsg = err.localizedDescription
            }
        }
    }
}

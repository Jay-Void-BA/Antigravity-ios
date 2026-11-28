//
//  FileBrowserView.swift
//  Antigravity for iOS — Full Alpine Linux file explorer, text/code editor, import & export
//

import SwiftUI
import UniformTypeIdentifiers

struct FileEntry: Identifiable, Hashable {
    let id: String
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date
}

struct FileBrowserView: View {
    let rootPath: URL
    let rootLabel: String
    @State private var currentDir: URL
    @State private var entries: [FileEntry] = []
    @State private var showHidden = false
    @State private var editingFile: FileEntry?
    @State private var showNewFolderAlert = false
    @State private var newItemName = ""
    @State private var showNewFileAlert = false
    @State private var showImporter = false
    @State private var shareURL: URL?
    @State private var toastMessage: String?

    init(rootPath: URL = RootfsManager.shared.dataPath, initialPath: URL? = nil, rootLabel: String = "/") {
        self.rootPath = rootPath
        self.rootLabel = rootLabel
        _currentDir = State(initialValue: initialPath ?? rootPath)
    }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumbBar
            List {
                if currentDir.standardized.path != rootPath.standardized.path {
                    Button {
                        currentDir = currentDir.deletingLastPathComponent()
                        reload()
                    } label: {
                        Label("..", systemImage: "arrow.turn.up.left")
                            .foregroundStyle(.secondary)
                    }
                }

                if entries.isEmpty {
                    Text("Empty directory")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    ForEach(entries) { entry in
                        Button {
                            if entry.isDirectory {
                                currentDir = entry.url
                                reload()
                            } else {
                                editingFile = entry
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: entry.isDirectory ? "folder.fill" : iconForFile(entry.name))
                                    .foregroundStyle(entry.isDirectory ? .blue : .secondary)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(entry.isDirectory ? "Folder" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if entry.isDirectory {
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .contextMenu {
                            if let linuxPath = RootfsManager.shared.linuxPath(forHostURL: entry.url) {
                                Button {
                                    UIPasteboard.general.string = linuxPath
                                    showToast("Copied \(linuxPath)")
                                } label: {
                                    Label("Copy Linux Path", systemImage: "doc.on.doc")
                                }
                            }
                            if !entry.isDirectory {
                                ShareLink(item: entry.url) {
                                    Label("Share / Export", systemImage: "square.and.arrow.up")
                                }
                            }
                            Button(role: .destructive) {
                                deleteEntry(entry)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .overlay(alignment: .bottom) {
            if let toast = toastMessage {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 16)
            }
        }
        .navigationTitle(currentLinuxDisplayPath)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button { showNewFileAlert = true } label: { Label("New File", systemImage: "doc.badge.plus") }
                    Button { showNewFolderAlert = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    Button { showImporter = true } label: { Label("Import from iOS Files", systemImage: "square.and.arrow.down") }
                    Divider()
                    Toggle("Show Hidden Files", isOn: $showHidden)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: showHidden) { _ in reload() }
        .sheet(item: $editingFile) { file in
            NavigationStack {
                FileEditorSheet(fileURL: file.url, fileName: file.name) {
                    reload()
                }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            let fm = FileManager.default
            for src in urls {
                let accessing = src.startAccessingSecurityScopedResource()
                defer { if accessing { src.stopAccessingSecurityScopedResource() } }
                let dst = currentDir.appendingPathComponent(src.lastPathComponent)
                try? fm.removeItem(at: dst)
                if (try? fm.copyItem(at: src, to: dst)) != nil {
                    RootfsManager.shared.registerSubtreeInMetaDB(hostRoot: dst)
                }
            }
            reload()
            showToast("Imported \(urls.count) item(s)")
        }
        .alert("New Folder", isPresented: $showNewFolderAlert) {
            TextField("Folder name", text: $newItemName)
            Button("Cancel", role: .cancel) { newItemName = "" }
            Button("Create") {
                let n = newItemName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty {
                    let dir = currentDir.appendingPathComponent(n)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    RootfsManager.shared.registerSubtreeInMetaDB(hostRoot: dir)
                    reload()
                }
                newItemName = ""
            }
        }
        .alert("New File", isPresented: $showNewFileAlert) {
            TextField("File name", text: $newItemName)
            Button("Cancel", role: .cancel) { newItemName = "" }
            Button("Create") {
                let n = newItemName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty {
                    let file = currentDir.appendingPathComponent(n)
                    try? "".write(to: file, atomically: true, encoding: .utf8)
                    RootfsManager.shared.registerSubtreeInMetaDB(hostRoot: file)
                    reload()
                }
                newItemName = ""
            }
        }
    }

    private var currentLinuxDisplayPath: String {
        RootfsManager.shared.linuxPath(forHostURL: currentDir) ?? currentDir.lastPathComponent
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button(rootLabel) {
                    currentDir = rootPath
                    reload()
                }
                .font(.caption.monospaced().weight(.semibold))
                let rel = currentDir.standardized.path.replacingOccurrences(of: rootPath.standardized.path, with: "")
                let parts = rel.split(separator: "/").map(String.init)
                ForEach(Array(parts.enumerated()), id: \.offset) { idx, part in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    Button(part) {
                        var target = rootPath
                        for p in parts.prefix(idx + 1) { target = target.appendingPathComponent(p) }
                        currentDir = target
                        reload()
                    }
                    .font(.caption.monospaced())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(ChatColors.secondaryBg)
    }

    private func reload() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: currentDir,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: showHidden ? [] : [.skipsHiddenFiles]
        ) else {
            entries = []
            return
        }
        entries = urls.compactMap { url in
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            return FileEntry(
                id: url.path,
                url: url,
                name: url.lastPathComponent,
                isDirectory: vals?.isDirectory ?? false,
                size: Int64(vals?.fileSize ?? 0),
                modified: vals?.contentModificationDate ?? .distantPast
            )
        }.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private func deleteEntry(_ entry: FileEntry) {
        if let linux = RootfsManager.shared.linuxPath(forHostURL: entry.url) {
            RootfsManager.shared.removeFakefsPath(linux)
        }
        try? FileManager.default.removeItem(at: entry.url)
        reload()
    }

    private func iconForFile(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "py", "js", "ts", "c", "h", "m", "go", "rs", "sh": return "chevron.left.forwardslash.chevron.right"
        case "md", "txt", "json", "yml", "yaml", "toml": return "doc.text"
        case "png", "jpg", "jpeg", "gif", "webp": return "photo"
        case "zip", "gz", "tar": return "archivebox"
        default: return "doc"
        }
    }

    private func showToast(_ msg: String) {
        toastMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if toastMessage == msg { toastMessage = nil }
        }
    }
}

private struct FileEditorSheet: View {
    let fileURL: URL
    let fileName: String
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var isBinary = false

    var body: some View {
        Group {
            if isBinary {
                VStack(spacing: 12) {
                    Image(systemName: "doc.fill").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Binary or large file cannot be edited as plain text.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    ShareLink(item: fileURL) {
                        Label("Export / Share File", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            } else {
                TextEditor(text: $text)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        }
        .navigationTitle(fileName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Close") { dismiss() }
            }
            if !isBinary {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        try? text.write(to: fileURL, atomically: true, encoding: .utf8)
                        onSaved()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            if let data = try? Data(contentsOf: fileURL), data.count < 2_000_000,
               let decoded = String(data: data, encoding: .utf8) {
                text = decoded
            } else {
                isBinary = true
            }
        }
    }
}

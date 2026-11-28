//
//  ChatComposerView.swift
//  Antigravity for iOS — OpenMinis-inspired input composer with /, @, attachments, voice, model & mode pills
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ChatComposerView: View {
    @ObservedObject var vm: ChatViewModel
    @StateObject private var speech = SpeechRecognizerManager()
    @FocusState private var isFocused: Bool

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var lastTranscriptCount = 0

    var body: some View {
        VStack(spacing: 6) {
            if vm.showSlashMenu {
                slashMenuOverlay
            } else if vm.showMentionMenu {
                mentionMenuOverlay
            }

            VStack(spacing: 6) {
                if !vm.pendingAttachments.isEmpty {
                    attachmentStrip
                }

                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Ask Antigravity, type / for commands or @ for files...", text: $vm.inputText, axis: .vertical)
                        .lineLimit(1...6)
                        .font(.system(size: 15.5))
                        .focused($isFocused)
                        .onChange(of: vm.inputText) { newVal in
                            vm.onInputChanged(newVal)
                        }
                        .onSubmit {
                            if !vm.isStreaming { vm.sendMessage() }
                        }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)

                HStack(spacing: 8) {
                    // Attach menu
                    Menu {
                        Button {
                            showPhotoPicker = true
                        } label: {
                            Label("Photo Library", systemImage: "photo")
                        }
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Attach File", systemImage: "doc")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 30, height: 30)
                            .background(ChatColors.inputIconBg, in: Circle())
                    }

                    // Model & Thinking Level Picker
                    Menu {
                        Section("Model") {
                            ForEach(vm.availableModels) { m in
                                Button {
                                    vm.changeModel(m.value)
                                } label: {
                                    HStack {
                                        Text(m.name)
                                        if vm.selectedModel == m.value {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                        Section("Thinking Level") {
                            ForEach(vm.availableThoughtLevels) { lvl in
                                Button {
                                    vm.changeThoughtLevel(lvl.value)
                                } label: {
                                    HStack {
                                        Text(lvl.name)
                                        if vm.selectedThoughtLevel == lvl.value {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .semibold))
                            Text(shortModelLabel)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(ChatColors.inputIconBg, in: Capsule())
                        .foregroundStyle(.primary)
                    }

                    // Execution Mode Picker
                    Menu {
                        ForEach(vm.availableModes) { mode in
                            Button {
                                vm.changeMode(mode.id)
                            } label: {
                                HStack {
                                    Text(mode.name)
                                    if vm.selectedMode == mode.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: modeIcon)
                                .font(.system(size: 10, weight: .semibold))
                            Text(modeLabel)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(modeTint.opacity(0.14), in: Capsule())
                        .foregroundStyle(modeTint)
                    }

                    Spacer(minLength: 4)

                    // Voice Dictation
                    Button {
                        if !speech.isRecording { lastTranscriptCount = 0 }
                        speech.toggleRecording()
                    } label: {
                        Image(systemName: speech.isRecording ? "waveform.circle.fill" : "mic")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(speech.isRecording ? .red : .secondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)

                    // Send or Stop Button
                    if vm.isStreaming {
                        Button {
                            vm.stopStreaming()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(Color.red, in: Circle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        let canSend = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !vm.pendingAttachments.isEmpty
                        Button {
                            vm.sendMessage()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(canSend ? Color(UIColor.systemBackground) : Color.secondary)
                                .frame(width: 32, height: 32)
                                .background(canSend ? ChatColors.sendButton : ChatColors.sendButtonDisabled, in: Circle())
                        }
                        .disabled(!canSend)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
            .background(ChatColors.inputBg, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(ChatColors.inputBorder.opacity(0.6), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let fileName = "photo_\(Int(Date().timeIntervalSince1970)).jpg"
                    let dst = RootfsManager.shared.hostURL(forLinuxPath: "/var/antigravity/attachments/\(fileName)")
                    try? FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: dst)
                    vm.pendingAttachments.append(ChatAttachment(fileName: fileName, mimeType: "image/jpeg", localPath: dst.path, isImage: true))
                }
                selectedPhotoItem = nil
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let fileName = url.lastPathComponent
                let dst = RootfsManager.shared.hostURL(forLinuxPath: "/var/antigravity/attachments/\(fileName)")
                try? FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: dst)
                if (try? FileManager.default.copyItem(at: url, to: dst)) != nil {
                    RootfsManager.shared.ensureParentDirsInMetaDB(for: "/var/antigravity/attachments/\(fileName)")
                    RootfsManager.shared.ensureFakefsMetadata(for: "/var/antigravity/attachments/\(fileName)", isDirectory: false)
                    let ext = url.pathExtension.lowercased()
                    let isImg = ["png", "jpg", "jpeg", "webp", "gif"].contains(ext)
                    vm.pendingAttachments.append(ChatAttachment(
                        fileName: fileName,
                        mimeType: isImg ? "image/\(ext == "jpg" ? "jpeg" : ext)" : "text/plain",
                        localPath: dst.path,
                        isImage: isImg
                    ))
                }
            }
        }
        .onChange(of: speech.transcript) { newText in
            guard speech.isRecording, newText.count > lastTranscriptCount else { return }
            let delta = String(newText.dropFirst(lastTranscriptCount))
            vm.inputText += delta
            lastTranscriptCount = newText.count
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(vm.pendingAttachments) { att in
                    HStack(spacing: 5) {
                        Image(systemName: att.isImage ? "photo" : "doc.text")
                            .font(.caption)
                        Text(att.fileName)
                            .font(.caption)
                            .lineLimit(1)
                        Button {
                            vm.pendingAttachments.removeAll { $0.id == att.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(ChatColors.secondaryBg, in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
    }

    private var slashMenuOverlay: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(vm.slashSuggestions.prefix(8)) { cmd in
                    Button {
                        vm.applySlashCommand(cmd)
                    } label: {
                        HStack {
                            Text("/\(cmd.name)")
                                .font(.subheadline.weight(.semibold).monospaced())
                                .foregroundStyle(.primary)
                            if let desc = cmd.description {
                                Text(desc)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 200)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(ChatColors.toolBorder, lineWidth: 0.7))
    }

    private var mentionMenuOverlay: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(vm.mentionFiles.prefix(8), id: \.self) { path in
                    Button {
                        vm.applyMentionFile(path)
                    } label: {
                        HStack {
                            Image(systemName: "doc.text")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 180)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(ChatColors.toolBorder, lineWidth: 0.7))
    }

    private var shortModelLabel: String {
        let name = vm.displayNameForModel(vm.selectedModel)
        if name.contains("Orchestrator") { return name }
        let short = name.replacingOccurrences(of: "Gemini ", with: "G")
        let effortShort = vm.selectedThoughtLevel == "xhigh" ? "XH" : String(vm.selectedThoughtLevel.prefix(1)).uppercased()
        return "\(short) · \(effortShort)"
    }

    private var modeLabel: String {
        switch vm.selectedMode {
        case "accept-edits": return "Edits"
        case "auto": return "Auto"
        case "plan": return "Plan"
        default: return "Ask"
        }
    }

    private var modeIcon: String {
        switch vm.selectedMode {
        case "accept-edits": return "pencil"
        case "auto": return "bolt.fill"
        case "plan": return "map"
        default: return "hand.raised"
        }
    }

    private var modeTint: Color {
        switch vm.selectedMode {
        case "auto": return .green
        case "plan": return .purple
        case "accept-edits": return .orange
        default: return .blue
        }
    }
}

//
//  ChatComposerView.swift
//  Antigravity for iOS — OpenMinis-inspired input composer with /, @, attachments, voice, model & mode pills
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ChatComposerView: View {
    @ObservedObject var vm: ChatViewModel
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
                        .lineLimit(1...(dynamicTypeSize.isAccessibilitySize ? 3 : 6))
                        .font(.body)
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

                composerActions
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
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

    @ViewBuilder
    private var composerActions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            compactActions
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    attachmentMenu
                    modelMenu
                    modeMenu
                    Spacer(minLength: 0)
                    dictationButton
                    submitButton
                }
                compactActions
            }
        }
    }

    private var compactActions: some View {
        HStack(spacing: 4) {
            attachmentMenu
            Menu {
                Menu("Model") { modelChoices }
                Menu("Thinking Level") { thoughtChoices }
                Menu("Mode") { modeMenuContent }
            } label: {
                actionIcon("Chat Options", systemImage: "slider.horizontal.3")
            }
            .accessibilityValue(Text(vm.displayNameForModel(vm.selectedModel) + ", " + selectedModeName))
            Spacer(minLength: 0)
            dictationButton
            submitButton
        }
    }

    private var attachmentMenu: some View {
        Menu {
            Button { showPhotoPicker = true } label: {
                Label("Photo Library", systemImage: "photo")
            }
            Button { showFileImporter = true } label: {
                Label("Attach File", systemImage: "doc")
            }
        } label: {
            actionIcon("Add Attachment", systemImage: "plus")
        }
    }

    private var modelMenu: some View {
        Menu {
            Section("Model") { modelChoices }
            Section("Thinking Level") { thoughtChoices }
        } label: {
            choicePill(shortModelLabel, systemImage: "sparkles", tint: .primary, background: ChatColors.inputIconBg)
        }
        .accessibilityLabel("Model and Thinking Level")
        .accessibilityValue(Text(vm.displayNameForModel(vm.selectedModel) + ", " + selectedThoughtName))
    }

    private var modeMenu: some View {
        Menu {
            modeMenuContent
        } label: {
            choicePill(modeLabel, systemImage: modeIcon, tint: modeTint, background: modeTint.opacity(0.14))
        }
        .accessibilityLabel("Mode")
        .accessibilityValue(Text(settings.autoSkipPermissions ? AppLocalized("Auto-Allow") : selectedModeName))
    }

    @ViewBuilder
    private var modeMenuContent: some View {
        modeChoices
        Divider()
        Toggle(isOn: Binding(
            get: { settings.autoSkipPermissions },
            set: { enabled in
                settings.autoSkipPermissions = enabled
                if enabled {
                    AntigravityACPClient.shared.approvePendingPermissions()
                }
            }
        )) {
            Label("Auto-Allow Permissions", systemImage: "checkmark.shield")
        }
    }

    private var modelChoices: some View {
        ForEach(vm.availableModels) { model in
            Button { vm.changeModel(model.value) } label: {
                Text(model.name)
                if vm.selectedModel == model.value { Image(systemName: "checkmark") }
            }
        }
    }

    private var thoughtChoices: some View {
        ForEach(vm.availableThoughtLevels) { level in
            Button { vm.changeThoughtLevel(level.value) } label: {
                Text(level.name)
                if vm.selectedThoughtLevel == level.value { Image(systemName: "checkmark") }
            }
        }
    }

    private var modeChoices: some View {
        ForEach(vm.availableModes) { mode in
            Button { vm.changeMode(mode.id) } label: {
                Text(mode.name)
                if vm.selectedMode == mode.id { Image(systemName: "checkmark") }
            }
        }
    }

    private func actionIcon(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: 32, height: 32)
            .background(ChatColors.inputIconBg, in: Circle())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private func choicePill(_ title: String, systemImage: String, tint: Color, background: Color) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(background, in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private var dictationButton: some View {
        Button {
            if !speech.isRecording { lastTranscriptCount = 0 }
            speech.toggleRecording()
        } label: {
            Image(systemName: speech.isRecording ? "waveform.circle.fill" : "mic")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(speech.isRecording ? Color.red : Color.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(speech.isRecording ? Text("Stop Dictation") : Text("Start Dictation"))
    }

    private var submitButton: some View {
        let isStreaming = vm.isStreaming
        let canSend = !vm.isLoadingHistory &&
            (!vm.pendingAttachments.isEmpty || !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let fill = isStreaming ? Color.red : (canSend ? ChatColors.sendButton : ChatColors.sendButtonDisabled)
        let foreground = isStreaming ? Color.white : (canSend ? ChatColors.background : Color.secondary)

        return Button {
            if isStreaming { vm.stopStreaming() }
            else { vm.sendMessage() }
        } label: {
            Image(systemName: isStreaming ? "stop.fill" : "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(foreground)
                .frame(width: 34, height: 34)
                .background(fill, in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!isStreaming && !canSend)
        .accessibilityLabel(isStreaming ? Text("Stop Generation") : Text("Send Message"))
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
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove Attachment")
                        .accessibilityValue(Text(att.fileName))
                    }
                    .padding(.leading, 10)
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
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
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
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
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
        if settings.autoSkipPermissions { return AppLocalized("Auto-Allow") }
        switch vm.selectedMode {
        case "accept-edits": return AppLocalized("Edits")
        case "auto": return AppLocalized("Auto")
        case "plan": return AppLocalized("Plan")
        case "default": return AppLocalized("Ask")
        default: return selectedModeName
        }
    }

    private var selectedModeName: String {
        vm.availableModes.first(where: { $0.id == vm.selectedMode })?.name ?? vm.selectedMode
    }

    private var selectedThoughtName: String {
        vm.availableThoughtLevels.first(where: { $0.value == vm.selectedThoughtLevel })?.name ?? vm.selectedThoughtLevel
    }

    private var modeIcon: String {
        if settings.autoSkipPermissions { return "checkmark.shield.fill" }
        switch vm.selectedMode {
        case "accept-edits": return "pencil"
        case "auto": return "bolt.fill"
        case "plan": return "map"
        default: return "hand.raised"
        }
    }

    private var modeTint: Color {
        if settings.autoSkipPermissions { return .orange }
        switch vm.selectedMode {
        case "auto": return .green
        case "plan": return .purple
        case "accept-edits": return .orange
        default: return .blue
        }
    }
}

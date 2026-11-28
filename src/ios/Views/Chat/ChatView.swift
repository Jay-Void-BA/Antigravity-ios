//
//  ChatView.swift
//  Antigravity for iOS — Main OpenMinis-inspired chat interface backed by local `agy` inside iSH-ARM64
//

import SwiftUI

struct ChatView: View {
    @ObservedObject private var vm: ChatViewModel
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var manager = AntigravityManager.shared
    @ObservedObject private var acp = AntigravityACPClient.shared

    @State private var detailToolBlock: ChatBlock?
    @State private var showTerminalSheet = false
    @State private var showFileBrowserSheet = false
    @State private var showTokenUsageSheet = false
    @State private var showWorkspaceAlert = false
    @State private var workspaceDraft = ""
    @State private var exportMarkdownText: String?

    init(sessionId: String) {
        _vm = ObservedObject(wrappedValue: ChatViewModelStore.shared.viewModel(for: sessionId))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let status = vm.statusMessage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(ChatColors.secondaryBg)
            }

            if let err = vm.errorBanner {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                    Spacer()
                    Button {
                        vm.errorBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if vm.messages.isEmpty {
                            emptyStarterView
                        } else {
                            ForEach(vm.messages) { message in
                                ChatMessageRowView(
                                    message: message,
                                    isActiveMessage: vm.isStreaming && message.id == vm.messages.last?.id,
                                    fontScale: settings.fontScale,
                                    onTapToolDetail: { block in detailToolBlock = block }
                                )
                                .id(message.id)
                            }
                        }

                        ForEach(vm.pendingPermissions) { req in
                            PermissionCardView(request: req) { option in
                                vm.respondPermission(req, option: option)
                            }
                            .id(req.id)
                        }

                        Color.clear.frame(height: 12).id("__bottom__")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: vm.messages.count) { _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("__bottom__", anchor: .bottom)
                    }
                }
                .onChange(of: vm.messages.last?.blocks.last?.content.count) { _ in
                    proxy.scrollTo("__bottom__", anchor: .bottom)
                }
                .onChange(of: vm.pendingPermissions.last?.id) { _ in
                    withAnimation { proxy.scrollTo("__bottom__", anchor: .bottom) }
                }
                .onAppear {
                    if !vm.messages.isEmpty {
                        DispatchQueue.main.async {
                            proxy.scrollTo("__bottom__", anchor: .bottom)
                        }
                    }
                }
            }

            Divider()
            ChatComposerView(vm: vm)
        }
        .background(ChatColors.background)
        .navigationTitle(vm.session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(vm.session.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(acp.isConnected ? Color.green : Color.secondary.opacity(0.5))
                            .frame(width: 6, height: 6)
                        Text(vm.session.workspacePath)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showTerminalSheet = true
                } label: {
                    Image(systemName: "terminal")
                }

                Menu {
                    Button {
                        showFileBrowserSheet = true
                    } label: {
                        Label("Browse Workspace Files", systemImage: "folder")
                    }
                    Button {
                        workspaceDraft = vm.session.workspacePath
                        showWorkspaceAlert = true
                    } label: {
                        Label("Change Workspace Path", systemImage: "folder.badge.gearshape")
                    }
                    Button {
                        showTokenUsageSheet = true
                    } label: {
                        Label("Token & Context Usage", systemImage: "chart.bar")
                    }
                    Button {
                        exportMarkdownText = ChatStore.shared.exportMarkdown(for: vm.sessionId)
                    } label: {
                        Label("Copy Conversation Markdown", systemImage: "doc.on.doc")
                    }
                    Divider()
                    Button(role: .destructive) {
                        vm.inputText = "/clear"
                        vm.sendMessage()
                    } label: {
                        Label("Clear Transcript", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $detailToolBlock) { block in
            ToolDetailSheet(block: block)
        }
        .sheet(isPresented: $showTokenUsageSheet) {
            TokenUsageSheet(session: vm.session, contextWindow: vm.contextWindow)
        }
        .sheet(isPresented: $showFileBrowserSheet) {
            NavigationStack {
                FileBrowserView(
                    rootPath: RootfsManager.shared.dataPath,
                    initialPath: RootfsManager.shared.hostURL(forLinuxPath: vm.session.workspacePath),
                    rootLabel: "/"
                )
            }
        }
        .fullScreenCover(isPresented: $showTerminalSheet) {
            NavigationStack {
                ISHTerminalView(
                    showCloseButton: true,
                    initCommand: "cd \(vm.session.workspacePath) && clear"
                )
            }
        }
        .alert("Workspace Directory", isPresented: $showWorkspaceAlert) {
            TextField("/root/workspace", text: $workspaceDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Apply") {
                let p = workspaceDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if p.hasPrefix("/") { vm.changeWorkspace(p) }
            }
        } message: {
            Text("Enter a Linux directory path inside Alpine Linux (e.g. /root/workspace).")
        }
        .onChange(of: exportMarkdownText) { md in
            if let md, !md.isEmpty {
                UIPasteboard.general.string = md
                exportMarkdownText = nil
            }
        }
    }

    private var emptyStarterView: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 36)
            Image(systemName: "sparkles")
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 68, height: 68)
                .background(
                    LinearGradient(colors: [.indigo, .blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )

            VStack(spacing: 5) {
                Text("Local Antigravity on iOS")
                    .font(.title3.weight(.bold))
                Text("Alpine Linux aarch64 · iSH-ARM64 · agy \(manager.installedAgyVersion)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            let starters: [(String, String, String)] = [
                (AppLocalized("Inspect Linux environment"), "terminal", "Run uname -a, check python3, git, and list /root/workspace."),
                (AppLocalized("Build a Python script"), "chevron.left.forwardslash.chevron.right", "Create a Python CLI script in /root/workspace and run tests."),
                (AppLocalized("Use /plan mode"), "map", "/plan Design a clean project structure in /root/workspace."),
                (AppLocalized("Git & Repo Workflow"), "arrow.triangle.branch", "Check git status and summarize files in the current workspace.")
            ]

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(starters, id: \.0) { title, icon, prompt in
                    Button {
                        vm.inputText = prompt
                        vm.sendMessage()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: icon)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(settings.accentChoice.color)
                            Text(title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(ChatColors.secondaryBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 6)
    }
}

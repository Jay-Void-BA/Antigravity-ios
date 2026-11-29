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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var detailToolBlock: ChatBlock?
    @State private var showTerminalSheet = false
    @State private var showFileBrowserSheet = false
    @State private var showTokenUsageSheet = false
    @State private var showPermissionReview = false
    @State private var isNearLatest = true
    @State private var showWorkspaceAlert = false
    @State private var workspaceDraft = ""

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
                        Label("Dismiss Error", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
            }

            transcript

            Divider()
            if !vm.pendingPermissions.isEmpty {
                permissionReviewButton
                Divider()
            }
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
                            .accessibilityHidden(true)
                        Text(vm.session.workspacePath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(acp.isConnected ? Text("Connected") : Text("Disconnected"))
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showTerminalSheet = true
                } label: {
                    Label("Terminal", systemImage: "terminal").labelStyle(.iconOnly)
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
                        Task {
                            let markdown = await ChatStore.shared.exportMarkdown(for: vm.sessionId)
                            if !markdown.isEmpty { UIPasteboard.general.string = markdown }
                        }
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
                    .disabled(vm.isLoadingHistory)
                } label: {
                    Label("More Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
            }
        }
        .sheet(item: $detailToolBlock) { block in
            ToolDetailSheet(block: block)
        }
        .sheet(isPresented: $showTokenUsageSheet) {
            TokenUsageSheet(session: vm.session, contextWindow: vm.contextWindow)
        }
        .sheet(isPresented: $showPermissionReview) {
            PermissionReviewSheet(vm: vm)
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
    }

    private enum TranscriptPosition: Hashable {
        case viewport
        case latest
    }

    private struct LatestDistanceKey: PreferenceKey {
        static var defaultValue: CGFloat? { nil }

        static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
            value = nextValue() ?? value
        }
    }

    private var transcript: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if vm.isLoadingHistory {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                        } else if vm.messages.isEmpty {
                            emptyStarterView
                        } else {
                            ForEach(vm.messages) { message in
                                ChatMessageRowView(
                                    message: message,
                                    isActiveMessage: vm.isStreaming && message.id == vm.messages.last?.id,
                                    fontScale: settings.fontScale,
                                    onTapToolDetail: { detailToolBlock = $0 }
                                )
                                .id(message.id)
                            }
                        }

                        ForEach(vm.pendingPermissions) { request in
                            PermissionCardView(request: request) { vm.respondPermission(request, option: $0) }
                        }

                        Color.clear.frame(height: 12)
                            .background {
                                GeometryReader { end in
                                    Color.clear.preference(
                                        key: LatestDistanceKey.self,
                                        value: end.frame(in: .named(TranscriptPosition.viewport)).maxY - viewport.size.height
                                    )
                                }
                            }
                            .id(TranscriptPosition.latest)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                }
                .coordinateSpace(name: TranscriptPosition.viewport)
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .bottomTrailing) {
                    if !isNearLatest && !vm.messages.isEmpty {
                        Button { scrollToLatest(proxy, animated: true) } label: {
                            Label("Jump to Latest", systemImage: "arrow.down")
                                .labelStyle(.iconOnly)
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .background(.regularMaterial, in: Circle())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .padding(12)
                    }
                }
                .onPreferenceChange(LatestDistanceKey.self) { [nearLatest = $isNearLatest] distance in
                    let near = (distance ?? .infinity) <= 72
                    if nearLatest.wrappedValue != near { nearLatest.wrappedValue = near }
                }
                .onChange(of: vm.messages.count) { count in
                    if count > 0 { scrollToLatest(proxy, animated: true) }
                }
                .onChange(of: vm.messages.last?.blocks.last?.content.utf8.count) { _ in
                    if isNearLatest { scrollToLatest(proxy) }
                }
                .onChange(of: vm.pendingPermissions.last?.id) { _ in
                    if isNearLatest { scrollToLatest(proxy, animated: true) }
                }
                .onAppear {
                    if !vm.messages.isEmpty {
                        DispatchQueue.main.async { scrollToLatest(proxy) }
                    }
                }
            }
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy, animated: Bool = false) {
        if animated && !reduceMotion {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(TranscriptPosition.latest, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(TranscriptPosition.latest, anchor: .bottom)
        }
    }

    private var permissionReviewButton: some View {
        Button { showPermissionReview = true } label: {
            HStack(spacing: 10) {
                Label("Review Permissions", systemImage: "hand.raised.fill")
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text(vm.pendingPermissions.count, format: .number)
                    .font(.caption.monospacedDigit())
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .background(ChatColors.secondaryBg)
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

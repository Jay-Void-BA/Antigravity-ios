//
//  ContentView.swift
//  Antigravity for iOS — OpenMinis-inspired home screen (iPad SplitView + iPhone NavigationStack)
//

import SwiftUI

enum ActiveSheet: String, Identifiable {
    case settings
    case rootfs
    case files
    case auth
    case runtime
    var id: String { rawValue }
}

struct ContentView: View {
    @ObservedObject private var store = ChatStore.shared
    @ObservedObject private var manager = AntigravityManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var urlBroker = OpenURLBroker.shared

    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedSessionId: String?
    @State private var navigationPath = NavigationPath()
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    @State private var searchText = ""
    @State private var searchResult: SearchResult?
    @State private var transcriptRevision: UInt64 = 0
    @State private var activeSheet: ActiveSheet?
    @State private var showTerminal = false
    @State private var browserURL: URL?

    // Folder & session dialogs
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var renamingSession: ChatSession?
    @State private var renameDraft = ""
    @State private var collapsedFolderIds: Set<String> = []

    private let isIPad = UIDevice.current.userInterfaceIdiom == .pad

    private struct SearchRequest: Equatable {
        let query: String
        let sessions: [ChatSession]
        let transcriptRevision: UInt64
    }

    private struct SearchResult {
        let query: String
        let hits: [ConversationSearchHit]
    }

    var body: some View {
        GeometryReader { geo in
            let isWide = isIPad && geo.size.width >= 720
            ZStack {
                if isWide {
                    NavigationSplitView(columnVisibility: $columnVisibility) {
                        sidebarContent(isSplit: true)
                    } detail: {
                        if let sid = selectedSessionId {
                            ChatView(sessionId: sid).id(sid)
                        } else {
                            emptyDetailView
                        }
                    }
                } else {
                    NavigationStack(path: $navigationPath) {
                        sidebarContent(isSplit: false)
                            .navigationDestination(for: String.self) { sid in
                                ChatView(sessionId: sid).id(sid)
                            }
                    }
                }

                if manager.isBooting {
                    bootOverlay
                }
            }
            .onOpenURL { url in
                guard url.scheme == "antigravity", url.host == "session" else { return }
                let sid = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                openSession(sid, isSplit: isWide)
            }
            .onReceive(NotificationHelper.shared.$pendingOpenSessionId.compactMap { $0 }) { sid in
                NotificationHelper.shared.pendingOpenSessionId = nil
                openSession(sid, isSplit: isWide)
            }
        }
        .tint(settings.accentChoice.color)
        .preferredColorScheme(settings.preferredColorScheme)
        .task {
            NotificationHelper.shared.requestAuthorization()
            try? await manager.ensureEnvironmentReady()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .inactive {
                ChatViewModelStore.shared.checkpointAllActive()
                BackgroundKeepAliveManager.shared.prepareForBackground()
            } else if phase == .background {
                ChatViewModelStore.shared.checkpointAllActive()
                store.flushTranscriptWrites()
                BackgroundKeepAliveManager.shared.enterBackground()
                if ISHKernel.shared.isBooted && settings.backgroundGovernorEnabled {
                    ISHKernel.shared.beginBackgroundCPUGovernor()
                }
            } else if phase == .active {
                BackgroundKeepAliveManager.shared.enterForeground()
                if ISHKernel.shared.isBooted {
                    ISHKernel.shared.endBackgroundCPUGovernor()
                }
                manager.refreshLocalStatus()
            }
        }
        .onReceive(urlBroker.$pendingURL.compactMap { $0 }) { url in
            guard !urlBroker.terminalVisible else { return }
            browserURL = url
            urlBroker.consume()
        }
        .sheet(item: $browserURL) { url in
            SafariSheetView(url: url).ignoresSafeArea()
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .settings:
                SettingsSheet(showTerminal: $showTerminal)
            case .rootfs:
                NavigationStack { RootfsManagementView() }
            case .files:
                NavigationStack { FileBrowserView(rootPath: RootfsManager.shared.dataPath, rootLabel: "/") }
            case .auth:
                NavigationStack { AuthSettingsView() }
            case .runtime:
                NavigationStack { AntigravityRuntimeView() }
            }
        }
        .fullScreenCover(isPresented: $showTerminal) {
            NavigationStack {
                ISHTerminalView(showCloseButton: true)
            }
        }
        .alert("New Folder", isPresented: $showNewFolderAlert) {
            TextField("Folder name", text: $newFolderName)
            Button("Cancel", role: .cancel) { newFolderName = "" }
            Button("Create") {
                let n = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty { store.createFolder(name: n) }
                newFolderName = ""
            }
        }
        .alert("Rename Conversation", isPresented: Binding(
            get: { renamingSession != nil },
            set: { if !$0 { renamingSession = nil } }
        )) {
            TextField("Title", text: $renameDraft)
            Button("Cancel", role: .cancel) { renamingSession = nil }
            Button("Save") {
                if let s = renamingSession { store.renameSession(s.id, title: renameDraft) }
                renamingSession = nil
            }
        }
    }

    // MARK: - Sidebar

    private func sidebarContent(isSplit: Bool) -> some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchRequest = query.isEmpty ? nil : SearchRequest(
            query: query, sessions: store.sessions, transcriptRevision: transcriptRevision
        )

        return ZStack(alignment: .bottom) {
            List {
                // Status / Runtime Install / Auth Banner
                if manager.isUpdatingAgy {
                    Section {
                        Button {
                            activeSheet = .runtime
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(.blue)
                                    Text(manager.updateProgressText)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(Int(manager.updateProgress * 100))%")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                                ProgressView(value: manager.updateProgress, total: 1.0)
                                    .progressViewStyle(.linear)
                                    .tint(.blue)
                                if !manager.formattedDownloadMetrics.isEmpty {
                                    Text(manager.formattedDownloadMetrics)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } else if manager.isReady && !manager.isAgyBinaryPresent {
                    Section {
                        Button {
                            activeSheet = .runtime
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .frame(width: 38, height: 38)
                                    .background(.blue, in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Install Official Antigravity CLI")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Download directly from Google with SHA-512 verification")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } else if manager.isReady && !manager.isAuthenticated {
                    Section {
                        Button {
                            activeSheet = .auth
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.badge.key.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .frame(width: 38, height: 38)
                                    .background(.indigo, in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Sign in to Antigravity")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Connect Google Account or Gemini API Key")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } else if let err = manager.bootError {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Linux Container Error", systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.red)
                            Text(err).font(.caption).foregroundStyle(.secondary)
                            Button("Retry Boot") {
                                Task { try? await manager.ensureEnvironmentReady() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }

                // Quick Environment Pill Row (OpenMinis-style)
                Section {
                    HStack(spacing: 10) {
                        quickTile(title: AppLocalized("Terminal"), subtitle: "Alpine aarch64", icon: "terminal.fill", color: .green) {
                            showTerminal = true
                        }
                        quickTile(title: AppLocalized("Files"), subtitle: "/root/workspace", icon: "folder.fill", color: .blue) {
                            activeSheet = .files
                        }
                        quickTile(title: AppLocalized("Rootfs"), subtitle: "agy \(manager.installedAgyVersion)", icon: "shippingbox.fill", color: .orange) {
                            activeSheet = .rootfs
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)
                }

                if !query.isEmpty {
                    searchSection(query: query, isSplit: isSplit)
                } else {
                    // Pinned
                    let pinned = store.sessions.filter { $0.pinnedAt != nil }
                    if !pinned.isEmpty {
                        Section("Pinned") {
                            ForEach(pinned) { s in sessionRowLink(s, isSplit: isSplit) }
                        }
                    }

                    // Folders
                    let sessionsByFolder = Dictionary(grouping: store.sessions, by: \.folderId)
                    ForEach(store.folders) { folder in
                        let members = sessionsByFolder[folder.id] ?? []
                        Section {
                            if !collapsedFolderIds.contains(folder.id) {
                                ForEach(members) { s in sessionRowLink(s, isSplit: isSplit) }
                            }
                        } header: {
                            HStack {
                                Button {
                                    if collapsedFolderIds.contains(folder.id) { collapsedFolderIds.remove(folder.id) }
                                    else { collapsedFolderIds.insert(folder.id) }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: collapsedFolderIds.contains(folder.id) ? "chevron.right" : "chevron.down")
                                            .font(.caption2)
                                        Image(systemName: "folder.fill")
                                            .foregroundStyle(.indigo)
                                        Text("\(folder.name) (\(members.count))")
                                    }
                                }
                                .buttonStyle(.plain)
                                Spacer()
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    store.deleteFolder(folder.id, deleteSessionsToo: false)
                                } label: {
                                    Label("Remove Folder", systemImage: "folder.badge.minus")
                                }
                            }
                        }
                    }

                    // Unfoldered & unpinned grouped by date
                    let rest = store.sessions.filter { $0.pinnedAt == nil && $0.folderId == nil }
                    let grouped = groupByDate(rest)
                    ForEach(grouped, id: \.title) { group in
                        Section(group.title) {
                            ForEach(group.items) { s in sessionRowLink(s, isSplit: isSplit) }
                        }
                    }

                    if store.sessions.isEmpty {
                        Section {
                            VStack(spacing: 10) {
                                Image(systemName: "bubble.left.and.sparkles")
                                    .font(.system(size: 32))
                                    .foregroundStyle(.secondary)
                                Text("No Conversations Yet")
                                    .font(.headline)
                                Text("Tap the compose button below to start chatting with your local Antigravity agent.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(
                text: $searchText,
                placement: isSplit ? .sidebar : .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search conversations"
            )
            .task(id: searchRequest) { await refreshSearch(query: query) }
            .onReceive(store.transcriptChanges) { _ in
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    transcriptRevision &+= 1
                }
            }

            DraggableFABCluster(
                onLeft: $settings.fabOnLeft,
                onNewChat: { createAndOpenNewChat(isSplit: isSplit) },
                onOpenTerminal: { showTerminal = true }
            )
        }
        .navigationTitle("Antigravity")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    activeSheet = .settings
                } label: {
                    Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { createAndOpenNewChat(isSplit: isSplit) } label: {
                    Label("New Chat", systemImage: "square.and.pencil").labelStyle(.iconOnly)
                }
                Menu {
                    Button { showNewFolderAlert = true } label: {
                        Label("New Folder", systemImage: "folder.badge.plus")
                    }
                    Divider()
                    Button { showTerminal = true } label: {
                        Label("Alpine Terminal", systemImage: "terminal")
                    }
                    Button { activeSheet = .files } label: {
                        Label("Linux File Browser", systemImage: "folder")
                    }
                    Button { activeSheet = .rootfs } label: {
                        Label("Rootfs Management", systemImage: "shippingbox")
                    }
                } label: {
                    Label("More Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
            }
        }
    }

    @ViewBuilder
    private func searchSection(query: String, isSplit: Bool) -> some View {
        if let searchResult, searchResult.query == query {
            let sessions = Dictionary(store.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let hits = searchResult.hits.filter { sessions[$0.id] != nil }
            Section("Search Results (\(hits.count))") {
                if hits.isEmpty {
                    Label("No Matching Conversations", systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(hits) { hit in
                        if let session = sessions[hit.id] {
                            sessionRowLink(session, snippet: hit.snippet, isSplit: isSplit)
                        }
                    }
                }
            }
        } else {
            Section {
                ProgressView("Searching conversations…")
            }
        }
    }

    private func refreshSearch(query: String) async {
        guard !query.isEmpty else {
            searchResult = nil
            return
        }
        if searchResult?.query != query {
            do {
                try await Task.sleep(nanoseconds: 180_000_000)
            } catch {
                return
            }
        }
        let hits = await store.search(query: query)
        guard !Task.isCancelled, searchText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
        searchResult = SearchResult(query: query, hits: hits)
    }

    private func quickTile(title: String, subtitle: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(color, in: Circle())
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func sessionRowLink(_ session: ChatSession, snippet: String? = nil, isSplit: Bool) -> some View {
        let row = SessionRowView(
            session: session,
            isRunning: store.activeSessionIds.contains(session.id),
            needsApproval: store.pendingApprovalSessionIds.contains(session.id),
            snippet: snippet
        )
        Group {
            if isSplit {
                Button {
                    selectedSessionId = session.id
                } label: {
                    row
                }
                .listRowBackground(selectedSessionId == session.id ? settings.accentChoice.color.opacity(0.12) : nil)
            } else {
                NavigationLink(value: session.id) {
                    row
                }
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                if selectedSessionId == session.id { selectedSessionId = nil }
                store.deleteSessions([session.id])
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                store.togglePin(session.id)
            } label: {
                Label(session.pinnedAt == nil ? "Pin" : "Unpin", systemImage: session.pinnedAt == nil ? "pin" : "pin.slash")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button { store.togglePin(session.id) } label: {
                Label(session.pinnedAt == nil ? "Pin" : "Unpin", systemImage: "pin")
            }
            Button {
                renamingSession = session
                renameDraft = session.title
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            if !store.folders.isEmpty {
                Menu("Move to Folder") {
                    Button("None") { store.moveSessions([session.id], toFolder: nil) }
                    ForEach(store.folders) { f in
                        Button(f.name) { store.moveSessions([session.id], toFolder: f.id) }
                    }
                }
            }
            Button {
                Task {
                    let markdown = await store.exportMarkdown(for: session.id)
                    if !markdown.isEmpty { UIPasteboard.general.string = markdown }
                }
            } label: {
                Label("Copy Markdown", systemImage: "doc.on.doc")
            }
            Divider()
            Button(role: .destructive) {
                if selectedSessionId == session.id { selectedSessionId = nil }
                store.deleteSessions([session.id])
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func openSession(_ sessionId: String, isSplit: Bool) {
        guard !sessionId.isEmpty, store.session(for: sessionId) != nil else { return }
        activeSheet = nil
        showTerminal = false
        if isSplit {
            selectedSessionId = sessionId
        } else {
            var path = NavigationPath()
            path.append(sessionId)
            navigationPath = path
        }
    }

    private func createAndOpenNewChat(isSplit: Bool) {
        let s = store.createSession()
        if isSplit {
            selectedSessionId = s.id
        } else {
            navigationPath.append(s.id)
        }
    }

    private var emptyDetailView: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(AppLocalized("No Conversation Selected"))
                .font(.title3.bold())
            Text(AppLocalized("Select a conversation or start a new one"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                createAndOpenNewChat(isSplit: true)
            } label: {
                Label("New Conversation", systemImage: "square.and.pencil")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bootOverlay: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: manager.bootProgress)
                    .progressViewStyle(.linear)
                    .frame(width: 220)
                Text("Starting Alpine Linux (iSH-ARM64)")
                    .font(.headline)
                Text(manager.bootMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(radius: 16)
        }
    }

    private func groupByDate(_ items: [ChatSession]) -> [(title: String, items: [ChatSession])] {
        let cal = Calendar.current
        let now = Date()
        var today: [ChatSession] = []
        var yesterday: [ChatSession] = []
        var week: [ChatSession] = []
        var older: [ChatSession] = []

        for s in items {
            if cal.isDateInToday(s.updatedAt) { today.append(s) }
            else if cal.isDateInYesterday(s.updatedAt) { yesterday.append(s) }
            else if let days = cal.dateComponents([.day], from: s.updatedAt, to: now).day, days <= 7 { week.append(s) }
            else { older.append(s) }
        }
        var out: [(String, [ChatSession])] = []
        if !today.isEmpty { out.append((AppLocalized("Today"), today)) }
        if !yesterday.isEmpty { out.append((AppLocalized("Yesterday"), yesterday)) }
        if !week.isEmpty { out.append((AppLocalized("Previous 7 Days"), week)) }
        if !older.isEmpty { out.append((AppLocalized("Older"), older)) }
        return out
    }
}

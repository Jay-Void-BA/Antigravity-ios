//
//  ChatViewModel.swift
//  Antigravity for iOS — Drives an active chat conversation over local `agy acp` (or stream-json)
//

import Foundation
import Combine

@MainActor
final class ChatViewModelStore {
    static let shared = ChatViewModelStore()
    private var cache: [String: ChatViewModel] = [:]
    private var accessOrder: [String] = []
    private let maxCached = 24

    private init() {}

    func viewModel(for sessionId: String) -> ChatViewModel {
        if let existing = cache[sessionId] {
            touch(sessionId)
            return existing
        }
        let vm = ChatViewModel(sessionId: sessionId)
        cache[sessionId] = vm
        touch(sessionId)
        evictIdleIfNeeded()
        return vm
    }

    func removeViewModel(for sessionId: String) {
        if let vm = cache.removeValue(forKey: sessionId) {
            vm.abandonTurn()
        }
        LiveActivityManager.shared.end(sessionId: sessionId, immediate: true)
        accessOrder.removeAll { $0 == sessionId }
    }

    func syncSessionTitle(for sessionId: String, title: String) {
        cache[sessionId]?.session.title = title
    }

    func checkpointAllActive() {
        for vm in cache.values {
            vm.checkpointNow()
        }
    }

    private func touch(_ id: String) {
        accessOrder.removeAll { $0 == id }
        accessOrder.append(id)
    }

    private func evictIdleIfNeeded() {
        guard cache.count > maxCached else { return }
        for id in accessOrder {
            guard cache.count > maxCached else { break }
            if let vm = cache[id], !vm.isStreaming, !vm.isConnecting, vm.pendingPermissions.isEmpty {
                vm.checkpointNow()
                cache.removeValue(forKey: id)
                accessOrder.removeAll { $0 == id }
            }
        }
    }
}

@MainActor
final class ChatViewModel: ObservableObject {
    let sessionId: String
    private let logger = AppLogger(category: "ChatVM")

    @Published var session: ChatSession
    @Published private(set) var messages: [ChatMessage] = [] {
        didSet {
            hasUnqueuedTranscriptChanges = true
            transcriptRevision &+= 1
        }
    }
    private(set) var transcriptRevision: UInt64 = 0
    @Published private(set) var isLoadingHistory = true
    @Published var inputText: String = ""
    @Published var pendingAttachments: [ChatAttachment] = []

    @Published var isStreaming: Bool = false
    @Published var isConnecting: Bool = false
    @Published var statusMessage: String?
    @Published var errorBanner: String?

    @Published var availableModels: [ACPConfigChoice] = ChatViewModel.defaultModelChoices
    @Published var availableThoughtLevels: [ACPConfigChoice] = ChatViewModel.defaultThoughtChoices
    @Published var availableModes: [ACPModeInfo] = ChatViewModel.defaultModes
    @Published var availableSlashCommands: [ACPSlashCommand] = ChatViewModel.defaultSlashCommands

    @Published var selectedModel: String
    @Published var selectedThoughtLevel: String
    @Published var selectedMode: String
    @Published var contextWindow = ACPContextWindow()
    @Published var pendingPermissions: [ACPPendingPermission] = []
    @Published private(set) var planSteps: [ACPPlanStep] = []

    // Slash & @-mention popups
    @Published var showSlashMenu = false
    @Published var slashSuggestions: [ACPSlashCommand] = []
    @Published var showMentionMenu = false
    @Published var mentionFiles: [String] = []

    private var acpSessionId: String?
    private var cancellables = Set<AnyCancellable>()
    private var streamClient: AntigravityStreamClient?
    private var turnTask: Task<Void, Never>?
    private var turnId: UUID?
    private var turnTransport: EngineTransportMode?
    private var isStopping = false
    private var activeAssistantMessageId: String?
    private var historyLoadTask: Task<Void, Never>?
    private var hasUnqueuedTranscriptChanges = false
    private var checkpointTask: Task<Void, Never>?
    private var mentionSearchTask: Task<Void, Never>?
    private var deltaFlushTask: Task<Void, Never>?
    private var pendingDeltas: [PendingDelta] = []
    private var pendingDeltaBytes = 0
    private var needsTranscriptRecap = false
    private var isReloadingSession = false

    private struct PendingDelta {
        let kind: AssistantBlockKind
        var content: String
        let startedAt: Date?
    }

    init(sessionId: String) {
        self.sessionId = sessionId
        let existing = ChatStore.shared.session(for: sessionId) ?? ChatStore.shared.createSession()
        self.session = existing
        self.acpSessionId = existing.acpSessionId
        self.selectedModel = existing.modelId
        self.selectedThoughtLevel = existing.thoughtLevel
        self.selectedMode = existing.modeId
        self.planSteps = existing.planSteps ?? []
        subscribeACPEvents()
        historyLoadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let history = await ChatStore.shared.loadMessages(for: sessionId)
            guard let self, !Task.isCancelled else { return }
            self.messages = history
            self.hasUnqueuedTranscriptChanges = false
            self.isLoadingHistory = false
            self.historyLoadTask = nil
        }
    }

    deinit {
        historyLoadTask?.cancel()
    }

    private func subscribeACPEvents() {
        AntigravityACPClient.shared.eventSubject
            .sink { [weak self] event in
                self?.handleACPEvent(event)
            }
            .store(in: &cancellables)
    }

    // MARK: - Input Autocomplete (/ slash & @ files)

    func onInputChanged(_ text: String) {
        resetMentionSearch()
        if text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") {
            let query = String(text.dropFirst()).lowercased()
            slashSuggestions = availableSlashCommands.filter {
                query.isEmpty || $0.name.lowercased().contains(query) || ($0.description?.lowercased().contains(query) ?? false)
            }
            showSlashMenu = !slashSuggestions.isEmpty
            return
        }
        showSlashMenu = false

        if let atRange = text.range(of: "@", options: .backwards) {
            let tail = String(text[atRange.upperBound...])
            if !tail.contains(" ") && !tail.contains("\n") {
                updateMentionFiles(query: tail)
                return
            }
        }
    }

    func applySlashCommand(_ cmd: ACPSlashCommand) {
        inputText = "/\(cmd.name) "
        showSlashMenu = false
    }

    func applyMentionFile(_ relPath: String) {
        if let atRange = inputText.range(of: "@", options: .backwards) {
            inputText = String(inputText[..<atRange.lowerBound]) + "@\(relPath) "
        }
        resetMentionSearch()
    }

    private func resetMentionSearch() {
        mentionSearchTask?.cancel()
        mentionSearchTask = nil
        if showMentionMenu { showMentionMenu = false }
    }

    private func updateMentionFiles(query: String) {
        let directory = RootfsManager.shared.hostURL(forLinuxPath: session.workspacePath)
        mentionSearchTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 120_000_000)
            } catch {
                return
            }
            let worker = Task.detached(priority: .userInitiated) {
                Self.findMentionFiles(in: directory, matching: query)
            }
            let found = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.mentionSearchTask = nil
            self.mentionFiles = found
            self.showMentionMenu = !found.isEmpty
        }
    }

    private nonisolated static func findMentionFiles(in directory: URL, matching query: String) -> [String] {
        guard !Task.isCancelled else { return [] }
        let workspace = directory.resolvingSymlinksInPath()
        guard let enumerator = FileManager.default.enumerator(
            at: workspace, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }

        let searchTerm = query.precomposedStringWithCanonicalMapping
        var matches: [String] = []
        while !Task.isCancelled, matches.count < 25, let url = enumerator.nextObject() as? URL {
            // The enumerator may return a canonical URL while the workspace
            // uses a symlink or an alternate system path such as /var.
            let relativePath = url.pathComponents.suffix(enumerator.level).joined(separator: "/")
            if searchTerm.isEmpty || relativePath.precomposedStringWithCanonicalMapping
                .range(of: searchTerm, options: .caseInsensitive) != nil {
                matches.append(relativePath)
            }
        }
        return matches
    }

    // MARK: - Sending Messages

    func sendMessage() {
        guard !isLoadingHistory else { return }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !pendingAttachments.isEmpty else { return }
        let clearsTranscript = trimmed == "/clear" || trimmed == "/new"
        guard !isStreaming || clearsTranscript else { return }

        errorBanner = nil
        let attachments = pendingAttachments
        inputText = ""
        pendingAttachments = []
        showSlashMenu = false
        resetMentionSearch()

        // Local shortcut commands
        if clearsTranscript {
            abandonTurn()
            messages.removeAll()
            acpSessionId = nil
            session.acpSessionId = nil
            planSteps = []
            session.planSteps = nil
            LiveActivityManager.shared.end(sessionId: sessionId, immediate: true)
            checkpointNow()
            ChatStore.shared.updateSession(session)
            return
        }

        let userMsg = ChatMessage(role: .user, text: trimmed, attachments: attachments)
        messages.append(userMsg)
        if session.title == "New Conversation", !trimmed.isEmpty {
            session.title = String(trimmed.prefix(48))
        }
        session.lastMessagePreview = trimmed.isEmpty ? "Sent \(attachments.count) attachment(s)" : trimmed
        ChatStore.shared.updateSession(session)

        let assistantMsg = ChatMessage(
            role: .assistant,
            blocks: [],
            modelLabel: displayNameForModel(selectedModel)
        )
        activeAssistantMessageId = assistantMsg.id
        messages.append(assistantMsg)
        checkpointNow()

        isStreaming = true
        ChatStore.shared.activeSessionIds.insert(sessionId)
        syncLiveActivity(phase: "running", urgent: true)

        let id = UUID()
        let transport = AppSettings.shared.engineTransport
        turnId = id
        turnTransport = transport
        turnTask = Task {
            if transport == .streamJSON {
                await runStreamJSONTurn(id: id, prompt: trimmed)
            } else {
                await runACPTurn(id: id, prompt: trimmed, attachments: attachments)
            }
        }
    }

    func stopStreaming() {
        guard isStreaming, !isStopping else { return }
        isStopping = true
        if turnTransport == .acp, let sid = acpSessionId,
           AntigravityACPClient.shared.cancelSession(sessionId: sid) {
            clearPendingPermissions()
            return
        }
        abandonTurn()
    }

    fileprivate func abandonTurn() {
        guard isStreaming else { return }
        if turnTransport == .acp, let sid = acpSessionId {
            AntigravityACPClient.shared.cancelSession(sessionId: sid)
        }
        streamClient?.cancel()
        turnTask?.cancel()
        finishTurn(error: nil, cancelled: true)
    }

    // MARK: - ACP Execution

    private func ensureACPSession() async throws -> String {
        try Task.checkCancellation()
        let client = AntigravityACPClient.shared
        if !client.isConnected {
            isConnecting = true
            statusMessage = AppLocalized("Starting local Antigravity engine...")
            defer { if !Task.isCancelled { clearConnectionStatus() } }
            try await client.ensureConnected(cwd: session.workspacePath)
            try Task.checkCancellation()
        }

        if let existing = acpSessionId {
            if client.isSessionLoaded(existing) {
                return existing
            }
            // Reload existing ACP session after app or `agy acp` process restart
            isConnecting = true
            isReloadingSession = true
            statusMessage = AppLocalized("Restoring Antigravity session...")
            defer {
                if !Task.isCancelled { clearConnectionStatus() }
            }
            do {
                let loaded = try await client.loadSession(sessionId: existing, cwd: session.workspacePath)
                try Task.checkCancellation()
                acpSessionId = loaded.sessionId
                session.acpSessionId = loaded.sessionId
                applySessionMetadata(loaded)
                ChatStore.shared.updateSession(session)
                return loaded.sessionId
            } catch {
                try Task.checkCancellation()
                logger.warning("session/load failed for \(existing) (\(error.localizedDescription)); creating fresh session with transcript recap")
                acpSessionId = nil
                needsTranscriptRecap = messages.count > 2
            }
        }

        if messages.count > 2 {
            needsTranscriptRecap = true
        }

        isConnecting = true
        statusMessage = AppLocalized("Creating Antigravity session...")
        defer { if !Task.isCancelled { clearConnectionStatus() } }

        let created = try await client.createSession(cwd: session.workspacePath)
        try Task.checkCancellation()
        acpSessionId = created.sessionId
        session.acpSessionId = created.sessionId
        applySessionMetadata(created)
        ChatStore.shared.updateSession(session)
        return created.sessionId
    }

    private func clearConnectionStatus() {
        isConnecting = false
        isReloadingSession = false
        statusMessage = nil
    }

    private func buildContextRecapPrefix() -> String? {
        // Take up to last 6 completed messages before the current turn so context survives hard restarts
        let prior = messages.dropLast(2).suffix(6)
        guard !prior.isEmpty else { return nil }
        var lines: [String] = ["[Previous conversation context]"]
        for m in prior {
            if m.role == .user {
                let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { lines.append("User: \(t.prefix(600))") }
            } else {
                let t = m.blocks.filter { $0.kind == .text }.map(\.content).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { lines.append("Assistant: \(t.prefix(800))") }
            }
        }
        guard lines.count > 1 else { return nil }
        lines.append("[Continue conversation]")
        return lines.joined(separator: "\n") + "\n\n"
    }

    private struct PromptAttachments: Sendable {
        var images: [(mimeType: String, base64Data: String)] = []
        var embeddedFiles: [(uri: String, text: String)] = []
    }

    private nonisolated static func prepareAttachments(_ attachments: [ChatAttachment]) async throws -> PromptAttachments {
        var prepared = PromptAttachments()
        for attachment in attachments {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: attachment.localPath)
            guard let data = try? Data(contentsOf: url) else { continue }
            if attachment.isImage {
                prepared.images.append((attachment.mimeType, data.base64EncodedString()))
            } else if let text = String(data: data, encoding: .utf8) {
                prepared.embeddedFiles.append(("file://\(attachment.fileName)", text))
            }
        }
        return prepared
    }

    private func runACPTurn(id: UUID, prompt: String, attachments: [ChatAttachment]) async {
        do {
            let sid = try await ensureACPSession()
            let prepared = attachments.isEmpty ? PromptAttachments() : try await Self.prepareAttachments(attachments)
            try Task.checkCancellation()

            var effectivePrompt = prompt
            if needsTranscriptRecap {
                needsTranscriptRecap = false
                if let recap = buildContextRecapPrefix() {
                    effectivePrompt = recap + prompt
                }
            }

            let result = try await AntigravityACPClient.shared.sendPrompt(
                sessionId: sid,
                text: effectivePrompt,
                images: prepared.images,
                embeddedFiles: prepared.embeddedFiles
            )
            guard turnId == id else { return }
            recordUsage(result.usage)
            finishTurn(error: nil, cancelled: isStopping || result.stopReason == "cancelled")
        } catch {
            guard turnId == id else { return }
            logger.error("ACP turn failed: \(error.localizedDescription)")
            finishTurn(error: isStopping ? nil : error.localizedDescription, cancelled: isStopping)
        }
    }

    private func runStreamJSONTurn(id: UUID, prompt: String) async {
        do {
            try Task.checkCancellation()
            try await AntigravityManager.shared.ensureEnvironmentReady()
        } catch {
            guard turnId == id else { return }
            finishTurn(error: error.localizedDescription)
            return
        }
        guard turnId == id else { return }

        let client = AntigravityStreamClient()
        streamClient = client
        let slug = selectedModel.contains("orchestrator") || selectedModel.contains("gpt-oss")
            ? selectedModel
            : "\(selectedModel)-\(selectedThoughtLevel)"

        client.runTurn(
            prompt: prompt,
            cwd: session.workspacePath,
            conversationId: acpSessionId,
            modelSlug: slug,
            effort: selectedThoughtLevel,
            mode: selectedMode,
            onConversationId: { [weak self] cid in
                guard let self, self.turnId == id, self.acpSessionId != cid else { return }
                self.acpSessionId = cid
                self.session.acpSessionId = cid
                ChatStore.shared.updateSession(self.session)
            },
            onTextDelta: { [weak self] delta in
                guard let self, self.turnId == id else { return }
                self.enqueueDelta(delta, kind: .text)
            },
            onToolStep: { [weak self] payload in
                guard let self, self.turnId == id else { return }
                self.upsertToolCall(payload)
            },
            onPlanUpdate: { [weak self] steps in
                guard let self, self.turnId == id else { return }
                self.updatePlanSteps(steps)
            },
            onComplete: { [weak self] result in
                guard let self, self.turnId == id else { return }
                switch result {
                case .success(let res):
                    self.recordUsage(res.usage)
                    self.finishTurn(error: nil)
                case .failure(let err):
                    self.finishTurn(error: err.localizedDescription)
                }
            }
        )
    }

    // MARK: - Model / Effort / Mode Switching

    func changeModel(_ modelValue: String) {
        selectedModel = modelValue
        session.modelId = modelValue
        ChatStore.shared.updateSession(session)
        guard let sid = acpSessionId, AntigravityACPClient.shared.isConnected else { return }
        Task {
            if let updated = try? await AntigravityACPClient.shared.setConfigOption(sessionId: sid, configId: "model", value: modelValue) {
                applyConfigOptions(updated)
            }
        }
    }

    func changeThoughtLevel(_ level: String) {
        selectedThoughtLevel = level
        session.thoughtLevel = level
        ChatStore.shared.updateSession(session)
        guard let sid = acpSessionId, AntigravityACPClient.shared.isConnected else { return }
        Task {
            if let updated = try? await AntigravityACPClient.shared.setConfigOption(sessionId: sid, configId: "thought_level", value: level) {
                applyConfigOptions(updated)
            }
        }
    }

    func changeMode(_ modeId: String) {
        selectedMode = modeId
        session.modeId = modeId
        ChatStore.shared.updateSession(session)
        guard let sid = acpSessionId, AntigravityACPClient.shared.isConnected else { return }
        Task {
            try? await AntigravityACPClient.shared.setMode(sessionId: sid, modeId: modeId)
        }
    }

    func changeWorkspace(_ newPath: String) {
        guard session.workspacePath != newPath else { return }
        abandonTurn()
        session.workspacePath = newPath
        acpSessionId = nil
        session.acpSessionId = nil
        ChatStore.shared.updateSession(session)
        onInputChanged(inputText)
    }

    // MARK: - Permission Approvals

    func respondPermission(_ request: ACPPendingPermission, option: ACPPermissionOption) {
        guard AntigravityACPClient.shared.respondPermission(request, optionId: option.optionId) else { return }
        pendingPermissions.removeAll { $0.id == request.id }
        if pendingPermissions.isEmpty {
            ChatStore.shared.pendingApprovalSessionIds.remove(sessionId)
        }
        if isStreaming {
            syncLiveActivity(phase: pendingPermissions.isEmpty ? "running" : "approval", urgent: true)
        }
    }

    private func clearPendingPermissions() {
        guard !pendingPermissions.isEmpty else { return }
        pendingPermissions.removeAll()
        ChatStore.shared.pendingApprovalSessionIds.remove(sessionId)
    }

    // MARK: - ACP Event Handling

    private func matchesSession(_ sid: String) -> Bool {
        if let mySid = acpSessionId {
            return sid == mySid
        }
        return turnTransport == .acp && isConnecting
    }

    private func isCurrentACPPrompt(_ sid: String) -> Bool {
        turnTransport == .acp && !isStopping && !isReloadingSession && sid == acpSessionId
    }

    private func handleACPEvent(_ event: ACPEvent) {
        switch event {
        case .textDelta(let sid, let text):
            guard isCurrentACPPrompt(sid) else { return }
            enqueueDelta(text, kind: .text)

        case .thoughtDelta(let sid, let text):
            guard isCurrentACPPrompt(sid) else { return }
            enqueueDelta(text, kind: .thinking)

        case .toolCall(let sid, let payload), .toolCallUpdate(let sid, let payload):
            guard isCurrentACPPrompt(sid) else { return }
            upsertToolCall(payload)

        case .permissionRequest(let req):
            guard isCurrentACPPrompt(req.sessionId) else { return }
            if !pendingPermissions.contains(where: { $0.id == req.id }) {
                flushPendingDeltas()
                pendingPermissions.append(req)
                ChatStore.shared.pendingApprovalSessionIds.insert(sessionId)
                syncLiveActivity(phase: "approval", detailOverride: req.toolCall.title, urgent: true)
            }

        case .permissionResolved(let rpcId, let sid):
            guard sid == acpSessionId else { return }
            pendingPermissions.removeAll { $0.rpcId == rpcId }
            if pendingPermissions.isEmpty {
                ChatStore.shared.pendingApprovalSessionIds.remove(sessionId)
            }
            if isStreaming {
                syncLiveActivity(phase: pendingPermissions.isEmpty ? "running" : "approval", urgent: true)
            }

        case .planUpdate(let sid, let steps):
            guard matchesSession(sid) else { return }
            updatePlanSteps(steps)

        case .availableCommands(let sid, let cmds):
            guard matchesSession(sid) else { return }
            if !cmds.isEmpty { availableSlashCommands = cmds }

        case .usageUpdate(let sid, let used, let size):
            guard matchesSession(sid) else { return }
            contextWindow = ACPContextWindow(used: used, size: size)

        case .sessionTitleUpdate(let sid, let title):
            guard sid == acpSessionId else { return }
            session.title = title
            ChatStore.shared.updateSession(session)

        case .modeUpdate(let sid, let modeId):
            guard sid == acpSessionId else { return }
            selectedMode = modeId
            session.modeId = modeId

        case .configOptionsUpdate(let sid, let opts):
            guard sid == acpSessionId else { return }
            applyConfigOptions(opts)

        case .stderrLine(let line):
            guard turnTransport == .acp else { return }
            if line.localizedCaseInsensitiveContains("authentication required") ||
               line.localizedCaseInsensitiveContains("not authenticated") {
                errorBanner = AppLocalized("Sign-in required. Open Settings → Antigravity Account to sign in with Google or Gemini API key.")
            }
        }
    }

    // MARK: - Checkpoint Persistence

    func checkpointNow() {
        flushPendingDeltas()
        checkpointTask?.cancel()
        checkpointTask = nil
        guard hasUnqueuedTranscriptChanges else { return }
        hasUnqueuedTranscriptChanges = false
        ChatStore.shared.saveMessages(messages, for: sessionId)
    }

    private func scheduleCheckpointSave() {
        guard checkpointTask == nil else { return }
        checkpointTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.checkpointNow()
        }
    }

    // MARK: - Assistant Block Mutation Helpers

    private func activeMessageIndex() -> Int? {
        guard let id = activeAssistantMessageId else { return nil }
        if messages.last?.id == id { return messages.indices.last }
        return messages.lastIndex { $0.id == id }
    }

    private func enqueueDelta(_ delta: String, kind: AssistantBlockKind) {
        guard activeAssistantMessageId != nil, !delta.isEmpty else { return }
        if let index = pendingDeltas.indices.last, pendingDeltas[index].kind == kind {
            pendingDeltas[index].content.append(delta)
        } else {
            pendingDeltas.append(PendingDelta(kind: kind, content: delta, startedAt: kind == .thinking ? Date() : nil))
        }
        pendingDeltaBytes += delta.utf8.count

        // A burst can arrive in one callback before the main actor can run the timer.
        if pendingDeltaBytes >= 64 * 1024 {
            flushPendingDeltas()
        } else if deltaFlushTask == nil {
            deltaFlushTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 32_000_000)
                guard !Task.isCancelled else { return }
                self?.flushPendingDeltas()
            }
        }
    }

    private func flushPendingDeltas() {
        deltaFlushTask?.cancel()
        deltaFlushTask = nil
        guard !pendingDeltas.isEmpty else { return }
        let deltas = pendingDeltas
        pendingDeltas.removeAll()
        pendingDeltaBytes = 0

        guard let idx = activeMessageIndex() else { return }
        var blocks = messages[idx].blocks
        for delta in deltas {
            if let last = blocks.indices.last, blocks[last].kind == delta.kind {
                blocks[last].content.append(delta.content)
            } else {
                blocks.append(ChatBlock(kind: delta.kind, content: delta.content, startedAt: delta.startedAt))
            }
        }
        messages[idx].blocks = blocks
        scheduleCheckpointSave()
    }

    private func upsertToolCall(_ payload: ACPToolCallPayload) {
        flushPendingDeltas()
        guard let idx = activeMessageIndex() else { return }
        if let bIdx = messages[idx].blocks.lastIndex(where: { $0.kind == .toolCall && $0.toolCallId == payload.toolCallId }) {
            var block = messages[idx].blocks[bIdx]
            if let status = payload.status { block.toolStatus = status }
            if !payload.name.isEmpty { block.toolName = payload.name }
            if !payload.kind.isEmpty { block.toolKind = payload.kind }
            if !payload.title.isEmpty { block.toolTitle = payload.title }
            if !payload.argsSummary.isEmpty { block.toolArgs = payload.argsSummary }
            if !payload.outputText.isEmpty { block.toolOutput = payload.outputText }
            if let dp = payload.diffPath { block.diffPath = dp }
            if let oldT = payload.diffOldText { block.diffOldText = oldT }
            if let newT = payload.diffNewText { block.diffNewText = newT }
            if payload.status == "completed" || payload.status == "failed" {
                block.finishedAt = block.finishedAt ?? Date()
            }
            messages[idx].blocks[bIdx] = block
        } else {
            let fallbackName = payload.name.isEmpty ? "tool" : payload.name
            let fallbackTitle = payload.title.isEmpty ? fallbackName : payload.title
            let fallbackKind = payload.kind.isEmpty ? "other" : payload.kind
            messages[idx].blocks.append(ChatBlock(
                kind: .toolCall,
                content: fallbackTitle,
                toolCallId: payload.toolCallId,
                toolName: fallbackName,
                toolTitle: fallbackTitle,
                toolKind: fallbackKind,
                toolStatus: payload.status ?? "in_progress",
                toolArgs: payload.argsSummary,
                toolOutput: payload.outputText,
                diffPath: payload.diffPath,
                diffOldText: payload.diffOldText,
                diffNewText: payload.diffNewText,
                startedAt: Date(),
                finishedAt: payload.status == "completed" || payload.status == "failed" ? Date() : nil
            ))
        }
        scheduleCheckpointSave()
        if isStreaming {
            syncLiveActivity(
                phase: pendingPermissions.isEmpty ? "running" : "approval",
                detailOverride: payload.title.isEmpty ? payload.name : payload.title
            )
        }
    }

    private func updatePlanSteps(_ steps: [ACPPlanStep]) {
        guard planSteps != steps else { return }
        planSteps = steps
        session.planSteps = steps.isEmpty ? nil : steps
        ChatStore.shared.updateSession(session)
        if isStreaming || !pendingPermissions.isEmpty {
            syncLiveActivity(phase: pendingPermissions.isEmpty ? "running" : "approval", urgent: true)
        }
    }

    private func syncLiveActivity(phase: String, detailOverride: String? = nil, urgent: Bool = false) {
        let completed = planSteps.reduce(0) { $0 + ($1.status == .done || $1.status == .skipped ? 1 : 0) }
        let statusText: String
        if phase == "approval" {
            statusText = AppLocalized("Approval Needed")
        } else if let active = planSteps.first(where: { $0.status == .inProgress }) {
            statusText = active.title
        } else {
            statusText = statusMessage ?? AppLocalized("Working...")
        }
        let detail = detailOverride ?? pendingPermissions.first?.toolCall.title ?? ""
        LiveActivityManager.shared.startOrUpdate(
            sessionId: sessionId,
            sessionTitle: session.title,
            phase: phase,
            statusText: statusText,
            detailText: detail,
            completedSteps: completed,
            totalSteps: planSteps.count,
            pendingApprovals: pendingPermissions.count,
            urgent: urgent
        )
    }

    private func recordUsage(_ usage: ACPUsage?) {
        guard let usage else { return }
        if let idx = activeMessageIndex() {
            messages[idx].usage = usage
        }
        session.totalInputTokens += usage.inputTokens
        session.totalOutputTokens += usage.outputTokens
        session.totalThoughtTokens += usage.thoughtTokens
    }

    private func finishTurn(error: String?, cancelled: Bool = false) {
        flushPendingDeltas()
        turnId = nil
        turnTransport = nil
        turnTask = nil
        streamClient = nil
        isStopping = false
        isStreaming = false
        clearConnectionStatus()
        clearPendingPermissions()
        ChatStore.shared.activeSessionIds.remove(sessionId)

        if let error, !error.isEmpty {
            errorBanner = error
            if let idx = activeMessageIndex() {
                messages[idx].blocks.append(ChatBlock(kind: .info, content: error))
            }
        } else if !cancelled, let idx = activeMessageIndex() {
            let preview = messages[idx].blocks
                .filter { $0.kind == .text }
                .map(\.content)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !preview.isEmpty {
                session.lastMessagePreview = String(preview.prefix(120))
                NotificationHelper.shared.notifyTurnFinished(title: session.title, preview: preview, sessionId: sessionId)
            }
        }

        let completedSteps = planSteps.reduce(0) { $0 + ($1.status == .done || $1.status == .skipped ? 1 : 0) }
        if cancelled {
            LiveActivityManager.shared.end(sessionId: sessionId, immediate: true)
        } else if let error, !error.isEmpty {
            LiveActivityManager.shared.end(
                sessionId: sessionId,
                phase: "error",
                statusText: AppLocalized("Failed"),
                detailText: error,
                completedSteps: completedSteps,
                totalSteps: planSteps.count
            )
        } else {
            LiveActivityManager.shared.end(
                sessionId: sessionId,
                phase: "done",
                statusText: AppLocalized("Completed"),
                detailText: session.lastMessagePreview,
                completedSteps: completedSteps,
                totalSteps: planSteps.count
            )
        }

        activeAssistantMessageId = nil
        checkpointNow()
        ChatStore.shared.updateSession(session)
    }

    private func applySessionMetadata(_ res: ACPSessionCreateResult) {
        if !res.availableModes.isEmpty { availableModes = res.availableModes }
        if let m = res.currentModeId { selectedMode = m; session.modeId = m }
        applyConfigOptions(res.configOptions)
    }

    private func applyConfigOptions(_ options: [ACPConfigOption]) {
        for opt in options {
            switch opt.id {
            case "model":
                if let choices = opt.options, !choices.isEmpty { availableModels = choices }
                if let cur = opt.currentValue { selectedModel = cur; session.modelId = cur }
            case "thought_level":
                if let choices = opt.options, !choices.isEmpty { availableThoughtLevels = choices }
                if let cur = opt.currentValue { selectedThoughtLevel = cur; session.thoughtLevel = cur }
            case "mode":
                if let cur = opt.currentValue { selectedMode = cur; session.modeId = cur }
            default:
                break
            }
        }
    }

    func displayNameForModel(_ value: String) -> String {
        availableModels.first(where: { $0.value == value })?.name ?? value
    }

    // MARK: - Defaults (Latest Antigravity 2026 Models & Modes)

    static var defaultModelChoices: [ACPConfigChoice] { [
        .init(value: "gemini-4-neon", name: "Gemini 4 Neon", description: AppLocalized("Frontier reasoning model")),
        .init(value: "gemini-4-carbon", name: "Gemini 4 Carbon", description: AppLocalized("Balanced reasoning model")),
        .init(value: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", description: AppLocalized("Fast everyday coding model")),
        .init(value: "gemini-pro-orchestrator-neon", name: "Orchestrator (Neon)", description: AppLocalized("Planner + fast executor")),
        .init(value: "gemini-pro-orchestrator", name: "Orchestrator (Carbon)", description: AppLocalized("Carbon planner + executor")),
        .init(value: "claude-opus-5-5", name: "Claude Opus 5.5", description: AppLocalized("Anthropic frontier model")),
        .init(value: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", description: AppLocalized("Anthropic balanced model")),
    ] }

    static var defaultThoughtChoices: [ACPConfigChoice] { [
        .init(value: "low", name: AppLocalized("Low"), description: nil),
        .init(value: "medium", name: AppLocalized("Medium"), description: nil),
        .init(value: "high", name: AppLocalized("High"), description: nil),
        .init(value: "xhigh", name: AppLocalized("Extra"), description: nil),
    ] }

    static var defaultModes: [ACPModeInfo] { [
        .init(id: "default", name: AppLocalized("Default"), description: AppLocalized("Ask before edits and commands.")),
        .init(id: "accept-edits", name: AppLocalized("Accept edits"), description: AppLocalized("Approve file edits automatically.")),
        .init(id: "auto", name: AppLocalized("Auto"), description: AppLocalized("Approve edits and safe commands automatically.")),
        .init(id: "plan", name: AppLocalized("Plan"), description: AppLocalized("Plan carefully before executing.")),
    ] }

    static var defaultSlashCommands: [ACPSlashCommand] { [
        .init(name: "goal", description: AppLocalized("Run autonomously until the goal is complete")),
        .init(name: "plan", description: AppLocalized("Plan carefully before executing")),
        .init(name: "boost", description: AppLocalized("Deep multi-agent reasoning loop")),
        .init(name: "swarm", description: AppLocalized("Coordinate parallel worker agents")),
        .init(name: "compact", description: AppLocalized("Summarize conversation to free context")),
        .init(name: "grill-me", description: AppLocalized("Interactive design alignment interview")),
        .init(name: "learn", description: AppLocalized("Save corrections as reusable skills or rules")),
        .init(name: "clear", description: AppLocalized("Clear conversation transcript")),
    ] }
}

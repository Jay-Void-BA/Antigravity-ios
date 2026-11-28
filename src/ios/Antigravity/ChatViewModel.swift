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
        accessOrder.removeAll { $0 == sessionId }
    }

    func syncSessionTitle(for sessionId: String, title: String) {
        cache[sessionId]?.session.title = title
    }

    func checkpointAllActive() {
        for vm in cache.values where vm.isStreaming || !vm.messages.isEmpty {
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
    @Published var messages: [ChatMessage] = []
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
    private var checkpointTask: Task<Void, Never>?
    private var needsTranscriptRecap = false
    private var isReloadingSession = false

    init(sessionId: String) {
        self.sessionId = sessionId
        let existing = ChatStore.shared.session(for: sessionId) ?? ChatStore.shared.createSession()
        self.session = existing
        self.acpSessionId = existing.acpSessionId
        self.selectedModel = existing.modelId
        self.selectedThoughtLevel = existing.thoughtLevel
        self.selectedMode = existing.modeId
        self.messages = ChatStore.shared.loadMessages(for: sessionId)

        subscribeACPEvents()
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
        if text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") {
            let query = String(text.dropFirst()).lowercased()
            slashSuggestions = availableSlashCommands.filter {
                query.isEmpty || $0.name.lowercased().contains(query) || ($0.description?.lowercased().contains(query) ?? false)
            }
            showSlashMenu = !slashSuggestions.isEmpty
            showMentionMenu = false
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
        showMentionMenu = false
    }

    func applySlashCommand(_ cmd: ACPSlashCommand) {
        inputText = "/\(cmd.name) "
        showSlashMenu = false
    }

    func applyMentionFile(_ relPath: String) {
        if let atRange = inputText.range(of: "@", options: .backwards) {
            inputText = String(inputText[..<atRange.lowerBound]) + "@\(relPath) "
        }
        showMentionMenu = false
    }

    private func updateMentionFiles(query: String) {
        let wsHost = RootfsManager.shared.hostURL(forLinuxPath: session.workspacePath)
        let q = query.lowercased()
        var found: [String] = []
        if let enumerator = FileManager.default.enumerator(at: wsHost, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            while let url = enumerator.nextObject() as? URL {
                guard found.count < 25 else { break }
                let rel = url.path.replacingOccurrences(of: wsHost.path + "/", with: "")
                if q.isEmpty || rel.lowercased().contains(q) {
                    found.append(rel)
                }
            }
        }
        mentionFiles = found
        showMentionMenu = !found.isEmpty
    }

    // MARK: - Sending Messages

    func sendMessage() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !pendingAttachments.isEmpty else { return }
        let clearsTranscript = trimmed == "/clear" || trimmed == "/new"
        guard !isStreaming || clearsTranscript else { return }

        errorBanner = nil
        let attachments = pendingAttachments
        inputText = ""
        pendingAttachments = []
        showSlashMenu = false
        showMentionMenu = false

        // Local shortcut commands
        if clearsTranscript {
            abandonTurn()
            messages.removeAll()
            acpSessionId = nil
            session.acpSessionId = nil
            ChatStore.shared.saveMessages(messages, for: sessionId)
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
        ChatStore.shared.saveMessages(messages, for: sessionId)

        isStreaming = true
        ChatStore.shared.activeSessionIds.insert(sessionId)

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
        guard AntigravityManager.shared.isAgyBinaryPresent else {
            throw NSError(domain: "Antigravity", code: 404, userInfo: [
                NSLocalizedDescriptionKey: AppLocalized("Antigravity CLI is not installed yet. Open Settings → Antigravity Runtime to download the official binary.")
            ])
        }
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

    private func runACPTurn(id: UUID, prompt: String, attachments: [ChatAttachment]) async {
        do {
            let sid = try await ensureACPSession()

            var effectivePrompt = prompt
            if needsTranscriptRecap {
                needsTranscriptRecap = false
                if let recap = buildContextRecapPrefix() {
                    effectivePrompt = recap + prompt
                }
            }

            // Build image & embedded file blocks
            var images: [(String, String)] = []
            var embeddedFiles: [(String, String)] = []
            for att in attachments {
                let url = URL(fileURLWithPath: att.localPath)
                guard let data = try? Data(contentsOf: url) else { continue }
                if att.isImage {
                    images.append((att.mimeType, data.base64EncodedString()))
                } else if let text = String(data: data, encoding: .utf8) {
                    embeddedFiles.append(("file://\(att.fileName)", text))
                }
            }

            let result = try await AntigravityACPClient.shared.sendPrompt(
                sessionId: sid,
                text: effectivePrompt,
                images: images,
                embeddedFiles: embeddedFiles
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
                self.appendTextDelta(delta)
            },
            onToolStep: { [weak self] payload in
                guard let self, self.turnId == id else { return }
                self.upsertToolCall(payload)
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
    }

    // MARK: - Permission Approvals

    func respondPermission(_ request: ACPPendingPermission, option: ACPPermissionOption) {
        guard AntigravityACPClient.shared.respondPermission(request, optionId: option.optionId) else { return }
        pendingPermissions.removeAll { $0.id == request.id }
        if pendingPermissions.isEmpty {
            ChatStore.shared.pendingApprovalSessionIds.remove(sessionId)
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
            appendTextDelta(text)

        case .thoughtDelta(let sid, let text):
            guard isCurrentACPPrompt(sid) else { return }
            appendThoughtDelta(text)

        case .toolCall(let sid, let payload), .toolCallUpdate(let sid, let payload):
            guard isCurrentACPPrompt(sid) else { return }
            upsertToolCall(payload)

        case .permissionRequest(let req):
            guard isCurrentACPPrompt(req.sessionId) else { return }
            if !pendingPermissions.contains(where: { $0.id == req.id }) {
                pendingPermissions.append(req)
                ChatStore.shared.pendingApprovalSessionIds.insert(sessionId)
            }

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
        checkpointTask?.cancel()
        checkpointTask = nil
        ChatStore.shared.saveMessages(messages, for: sessionId)
    }

    private func scheduleCheckpointSave() {
        guard checkpointTask == nil else { return }
        checkpointTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.checkpointTask = nil
            ChatStore.shared.saveMessages(self.messages, for: self.sessionId)
        }
    }

    // MARK: - Assistant Block Mutation Helpers

    private func activeMessageIndex() -> Int? {
        guard let id = activeAssistantMessageId else { return nil }
        if messages.last?.id == id { return messages.indices.last }
        return messages.lastIndex { $0.id == id }
    }

    private func appendTextDelta(_ delta: String) {
        guard let idx = activeMessageIndex() else { return }
        if let last = messages[idx].blocks.last, last.kind == .text {
            messages[idx].blocks[messages[idx].blocks.count - 1].content += delta
        } else {
            messages[idx].blocks.append(ChatBlock(kind: .text, content: delta))
        }
        scheduleCheckpointSave()
    }

    private func appendThoughtDelta(_ delta: String) {
        guard let idx = activeMessageIndex() else { return }
        if let last = messages[idx].blocks.last, last.kind == .thinking {
            messages[idx].blocks[messages[idx].blocks.count - 1].content += delta
        } else {
            messages[idx].blocks.append(ChatBlock(kind: .thinking, content: delta, startedAt: Date()))
        }
        scheduleCheckpointSave()
    }

    private func upsertToolCall(_ payload: ACPToolCallPayload) {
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
                NotificationHelper.shared.notifyTurnFinished(title: session.title, preview: preview)
            }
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

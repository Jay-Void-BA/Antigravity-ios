//
//  AntigravityACPClient.swift
//  Antigravity for iOS — JSON-RPC 2.0 client driving `agy acp` inside iSH-ARM64
//

import Foundation
import Combine

enum ACPError: LocalizedError {
    case notBooted
    case agyNotInstalled
    case processStartFailed
    case rpcError(code: Int, message: String)
    case invalidResponse
    case processTerminated(Int)
    case requestTimedOut(String)
    case sessionNotLoaded
    case promptInProgress

    var errorDescription: String? {
        switch self {
        case .notBooted: return "Alpine Linux iSH kernel is not booted."
        case .agyNotInstalled: return "Antigravity CLI (agy) is not installed inside Alpine Linux."
        case .processStartFailed: return "Failed to launch `agy acp` inside iSH-ARM64."
        case .rpcError(let code, let msg): return "Antigravity ACP error (\(code)): \(msg)"
        case .invalidResponse: return "Invalid JSON-RPC response from `agy acp`."
        case .processTerminated(let code): return "`agy acp` exited unexpectedly (code \(code))."
        case .requestTimedOut(let method): return "`agy acp` timed out waiting for \(method)."
        case .sessionNotLoaded: return "The Antigravity session is no longer loaded. Send the message again to reconnect."
        case .promptInProgress: return "The Antigravity session is still processing its previous prompt."
        }
    }
}

@MainActor
final class AntigravityACPClient: ObservableObject {
    static let shared = AntigravityACPClient()
    private let logger = AppLogger(category: "ACPClient")

    @Published private(set) var isConnected = false
    @Published private(set) var isStarting = false
    @Published private(set) var serverInfo: ACPAgentInfo?
    @Published private(set) var authMethods: [ACPAuthMethod] = []
    @Published private(set) var tierInfo: ACPTierInfo?
    @Published private(set) var lastStderr: String = ""

    let eventSubject = PassthroughSubject<ACPEvent, Never>()

    private struct PendingCall {
        let continuation: CheckedContinuation<[String: JSONValue], Error>
        let timeout: Task<Void, Never>?
    }

    private struct ActivePrompt {
        let token = UUID()
        var cancellation: Task<Void, Never>?
    }

    private let decoder = JSONDecoder()
    private var process: ISHInteractiveProcess?
    private var connectionId = UUID()
    private var startTask: Task<Void, Error>?
    private var nextId: Int = 1
    private var pendingCalls: [String: PendingCall] = [:]
    private var loadedSessionIds: Set<String> = []
    private var activePrompts: [String: ActivePrompt] = [:]
    private var pendingPermissions: [JSONRPCID: ACPPendingPermission] = [:]

    private init() {}

    func isSessionLoaded(_ sessionId: String) -> Bool {
        isConnected && loadedSessionIds.contains(sessionId)
    }

    func ensureConnected(cwd: String? = nil) async throws {
        if isConnected, let proc = process, proc.isRunning {
            return
        }
        try await start(cwd: cwd ?? AppSettings.shared.defaultWorkspace)
    }

    func start(cwd: String) async throws {
        if let startTask {
            return try await startTask.value
        }

        stop()
        isStarting = true
        let id = connectionId
        let task = Task {
            defer {
                if self.connectionId == id {
                    self.startTask = nil
                    self.isStarting = false
                }
            }
            do {
                try await self.launch(cwd: cwd, connectionId: id)
            } catch {
                if self.connectionId == id {
                    self.disconnect(error: error)
                }
                throw error
            }
        }
        startTask = task
        try await task.value
    }

    private func launch(cwd: String, connectionId id: UUID) async throws {
        try await AntigravityManager.shared.ensureEnvironmentReady()
        try Task.checkCancellation()
        guard ISHKernel.shared.isBooted else { throw ACPError.notBooted }
        guard AntigravityManager.shared.isAgyBinaryPresent else { throw ACPError.agyNotInstalled }

        let proc = ISHInteractiveProcess()
        var args = ["acp"]
        if AppSettings.shared.autoSkipPermissions {
            args.append("--dangerously-skip-permissions")
        }

        let env = AntigravityManager.shared.buildExecutionEnvironment()
        logger.info("Starting local `agy \(args.joined(separator: " "))` in \(cwd)")

        let started = proc.start(
            withExecutable: "/usr/local/bin/agy",
            arguments: args,
            workingDirectory: cwd,
            environment: env,
            lineCallback: { [weak self] line, isStdErr in
                MainActor.assumeIsolated {
                    guard let self, self.connectionId == id else { return }
                    self.handleOutputLine(line, isStdErr: isStdErr)
                }
            },
            exitCallback: { [weak self] exitCode in
                MainActor.assumeIsolated {
                    guard let self, self.connectionId == id else { return }
                    self.handleProcessExit(Int(exitCode))
                }
            }
        )
        guard started else {
            logger.error("ISHInteractiveProcess failed to launch /usr/local/bin/agy")
            throw ACPError.processStartFailed
        }
        process = proc

        let initResult = try await sendInitialize()
        try Task.checkCancellation()
        guard proc.isRunning else { throw ACPError.processTerminated(-1) }
        serverInfo = initResult.agentInfo
        authMethods = initResult.authMethods
        isConnected = true
        logger.info("Connected to \(initResult.agentInfo.name) v\(initResult.agentInfo.version)")
    }

    func stop() {
        connectionId = UUID()
        startTask?.cancel()
        startTask = nil
        isStarting = false
        disconnect(error: ACPError.processTerminated(-1))
    }

    private func disconnect(error: Error) {
        process?.terminate()
        process = nil
        isConnected = false
        loadedSessionIds.removeAll()
        pendingPermissions.removeAll()
        for prompt in activePrompts.values {
            prompt.cancellation?.cancel()
        }
        activePrompts.removeAll()
        let calls = pendingCalls
        pendingCalls.removeAll()
        for call in calls.values {
            call.timeout?.cancel()
            call.continuation.resume(throwing: error)
        }
    }

    // MARK: - ACP RPC Methods

    private func sendInitialize() async throws -> ACPInitializeResult {
        let params: [String: Any] = [
            "protocolVersion": 1,
            "clientCapabilities": [:] as [String: Any],
            "clientInfo": [
                "name": "Antigravity iOS",
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
            ]
        ]
        let res = try await call(method: "initialize", params: params, timeout: 30_000_000_000)
        let protoVer = res["protocolVersion"]?.intValue ?? 1
        let infoObj = res["agentInfo"]?.objectValue ?? [:]
        let info = ACPAgentInfo(
            name: infoObj["name"]?.stringValue ?? "Antigravity ACP Server",
            version: infoObj["version"]?.stringValue ?? "unknown"
        )
        let methods: [ACPAuthMethod] = (res["authMethods"]?.arrayValue ?? []).compactMap { val in
            guard let o = val.objectValue, let id = o["id"]?.stringValue, let name = o["name"]?.stringValue else { return nil }
            return ACPAuthMethod(id: id, name: name, description: o["description"]?.stringValue)
        }
        let caps = res["agentCapabilities"]?.objectValue ?? [:]
        let promptCaps = caps["promptCapabilities"]?.objectValue ?? [:]
        let supportsImages = (promptCaps["image"] == .bool(true))
        let supportsLoad = (caps["loadSession"] == .bool(true)) || (caps["load_session"] == .bool(true))
        return ACPInitializeResult(
            protocolVersion: protoVer,
            agentInfo: info,
            authMethods: methods,
            supportsImages: supportsImages,
            supportsLoadSession: supportsLoad
        )
    }

    func createSession(cwd: String, mcpServers: [[String: Any]] = []) async throws -> ACPSessionCreateResult {
        try await ensureConnected(cwd: cwd)
        let res = try await call(method: "session/new", params: [
            "cwd": cwd,
            "mcpServers": mcpServers
        ])
        let parsed = parseSessionCreateResult(res)
        if !parsed.sessionId.isEmpty {
            loadedSessionIds.insert(parsed.sessionId)
        }
        return parsed
    }

    func loadSession(sessionId: String, cwd: String) async throws -> ACPSessionCreateResult {
        try await ensureConnected(cwd: cwd)
        let res = try await call(method: "session/load", params: [
            "sessionId": sessionId,
            "cwd": cwd,
            "mcpServers": [] as [[String: Any]]
        ])
        let parsed = parseSessionCreateResult(res, fallbackSessionId: sessionId)
        if !parsed.sessionId.isEmpty {
            loadedSessionIds.insert(parsed.sessionId)
        }
        return parsed
    }

    func listRemoteSessions(cwd: String? = nil) async throws -> [ACPSessionSummary] {
        try await ensureConnected(cwd: cwd)
        var params: [String: Any] = [:]
        if let cwd { params["cwd"] = cwd }
        let res = try await call(method: "session/list", params: params)
        let arr = res["sessions"]?.arrayValue ?? []
        return arr.compactMap { item in
            guard let o = item.objectValue,
                  let sid = o["sessionId"]?.stringValue ?? o["id"]?.stringValue else { return nil }
            return ACPSessionSummary(
                sessionId: sid,
                title: o["title"]?.stringValue ?? "Untitled Session",
                cwd: o["cwd"]?.stringValue,
                updatedAt: o["updatedAt"]?.stringValue
            )
        }
    }

    func sendPrompt(
        sessionId: String,
        text: String,
        images: [(mimeType: String, base64Data: String)] = [],
        embeddedFiles: [(uri: String, text: String)] = []
    ) async throws -> ACPPromptResult {
        try Task.checkCancellation()
        guard isSessionLoaded(sessionId) else { throw ACPError.sessionNotLoaded }
        guard activePrompts[sessionId] == nil else { throw ACPError.promptInProgress }
        let prompt = ActivePrompt()
        activePrompts[sessionId] = prompt
        defer {
            if let active = activePrompts[sessionId], active.token == prompt.token {
                active.cancellation?.cancel()
                activePrompts.removeValue(forKey: sessionId)
                cancelPendingPermissions(for: sessionId)
            }
        }
        var blocks: [[String: Any]] = []
        for file in embeddedFiles {
            blocks.append([
                "type": "resource",
                "resource": [
                    "uri": file.uri,
                    "text": file.text
                ]
            ])
        }
        for img in images {
            blocks.append([
                "type": "image",
                "mimeType": img.mimeType,
                "data": img.base64Data
            ])
        }
        if !text.isEmpty {
            blocks.append(["type": "text", "text": text])
        }
        let res = try await call(method: "session/prompt", params: [
            "sessionId": sessionId,
            "prompt": blocks
        ])
        let stopReason = res["stopReason"]?.stringValue ?? "end_turn"
        var usage: ACPUsage?
        if let u = res["usage"]?.objectValue {
            usage = ACPUsage(
                inputTokens: u["inputTokens"]?.intValue ?? 0,
                outputTokens: u["outputTokens"]?.intValue ?? 0,
                cachedReadTokens: u["cachedReadTokens"]?.intValue ?? 0,
                cachedWriteTokens: u["cachedWriteTokens"]?.intValue ?? 0,
                thoughtTokens: u["thoughtTokens"]?.intValue ?? 0,
                totalTokens: u["totalTokens"]?.intValue ?? 0
            )
        }
        return ACPPromptResult(stopReason: stopReason, usage: usage)
    }

    @discardableResult
    func cancelSession(sessionId: String) -> Bool {
        guard let prompt = activePrompts[sessionId] else { return false }
        if prompt.cancellation != nil { return true }

        activePrompts[sessionId]?.cancellation = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self, !Task.isCancelled,
                  self.activePrompts[sessionId]?.token == prompt.token else { return }
            self.logger.warning("Timed out waiting for ACP prompt cancellation for \(sessionId)")
            self.stop()
        }
        if writeJSON([
            "jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionId]
        ]) {
            cancelPendingPermissions(for: sessionId)
        } else {
            stop()
        }
        return true
    }

    func setConfigOption(sessionId: String, configId: String, value: String) async throws -> [ACPConfigOption] {
        let res = try await call(method: "session/set_config_option", params: [
            "sessionId": sessionId,
            "configId": configId,
            "value": value
        ])
        return parseConfigOptions(res["configOptions"]?.arrayValue ?? [])
    }

    func setMode(sessionId: String, modeId: String) async throws {
        _ = try await call(method: "session/set_mode", params: [
            "sessionId": sessionId,
            "modeId": modeId
        ])
    }

    func setModel(sessionId: String, modelId: String) async throws {
        _ = try await call(method: "session/set_model", params: [
            "sessionId": sessionId,
            "modelId": modelId
        ])
    }

    func authenticate(methodId: String) async throws {
        try await ensureConnected()
        _ = try await call(method: "authenticate", params: ["methodId": methodId])
    }

    func logout() async throws {
        try await ensureConnected()
        _ = try await call(method: "auth/logout", params: [:])
    }

    func respondPermission(_ request: ACPPendingPermission, optionId: String) -> Bool {
        guard let pending = pendingPermissions[request.rpcId], pending == request,
              pending.options.contains(where: { $0.optionId == optionId }) else { return false }
        logger.info("Responding to permission \(request.rpcId) with optionId=\(optionId)")
        guard writePermissionResult(id: request.rpcId, outcome: ["outcome": "selected", "optionId": optionId]) else {
            stop()
            return false
        }
        pendingPermissions.removeValue(forKey: request.rpcId)
        return true
    }

    private func cancelPendingPermissions(for sessionId: String) {
        for request in pendingPermissions.values.filter({ $0.sessionId == sessionId }) {
            pendingPermissions.removeValue(forKey: request.rpcId)
            cancelPermission(id: request.rpcId)
        }
    }

    private func cancelPermission(id: JSONRPCID) {
        if !writePermissionResult(id: id, outcome: ["outcome": "cancelled"]) {
            stop()
        }
    }

    private func writePermissionResult(id: JSONRPCID, outcome: [String: String]) -> Bool {
        writeJSON([
            "jsonrpc": "2.0",
            "id": id.wireValue,
            "result": ["outcome": outcome]
        ])
    }

    // MARK: - Low-level JSON-RPC

    private func call(method: String, params: [String: Any], timeout: UInt64? = nil) async throws -> [String: JSONValue] {
        try Task.checkCancellation()
        guard let proc = process, proc.isRunning else {
            throw ACPError.processTerminated(-1)
        }
        let id = nextId
        nextId += 1
        let key = "\(id)"

        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params
        ]
        return try await withCheckedThrowingContinuation { cont in
            let deadline = timeout.map { duration in
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: duration)
                    guard !Task.isCancelled else { return }
                    self?.completeCall(key, with: .failure(ACPError.requestTimedOut(method)))
                }
            }
            pendingCalls[key] = PendingCall(continuation: cont, timeout: deadline)
            if !writeJSON(payload) {
                completeCall(key, with: .failure(ACPError.processTerminated(-1)))
            }
        }
    }

    private func completeCall(_ key: String, with result: Result<[String: JSONValue], Error>) {
        guard let pending = pendingCalls.removeValue(forKey: key) else { return }
        pending.timeout?.cancel()
        pending.continuation.resume(with: result)
    }

    private func writeJSON(_ object: [String: Any]) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: []) else { return false }
        data.append(0x0A)
        return process?.writeData(data) == true
    }

    // MARK: - Incoming Stream Handling

    private func handleOutputLine(_ line: String, isStdErr: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if isStdErr {
            lastStderr = trimmed
            logger.debug("[agy stderr] \(trimmed)")
            eventSubject.send(.stderrLine(trimmed))
            // Detect OAuth URL printed on stderr if BROWSER shim didn't trigger
            if let url = extractAuthURL(from: trimmed) {
                OpenURLBroker.shared.offer(url)
            }
            return
        }

        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let json = try? decoder.decode(JSONValue.self, from: data),
              let root = json.objectValue else {
            logger.debug("[agy stdout non-json] \(trimmed.prefix(160))")
            return
        }

        let method = root["method"]?.stringValue
        let hasId = root["id"] != nil

        // 1. Server-to-client request (e.g. session/request_permission)
        if let method, hasId, let rpcId = decodeID(root["id"]) {
            handleServerRequest(id: rpcId, method: method, params: root["params"]?.objectValue ?? [:])
            return
        }

        // 2. Notification (e.g. session/update)
        if let method {
            handleNotification(method: method, params: root["params"]?.objectValue ?? [:])
            return
        }

        // 3. Response to our outgoing call
        if hasId, let rpcId = decodeID(root["id"]) {
            let key = rpcId.description
            if let errObj = root["error"]?.objectValue {
                let code = errObj["code"]?.intValue ?? -1
                let msg = errObj["message"]?.stringValue ?? "Unknown RPC error"
                completeCall(key, with: .failure(ACPError.rpcError(code: code, message: msg)))
            } else if let resObj = root["result"]?.objectValue {
                completeCall(key, with: .success(resObj))
            } else {
                completeCall(key, with: .success([:]))
            }
        }
    }

    private func handleServerRequest(id: JSONRPCID, method: String, params: [String: JSONValue]) {
        if method == "session/request_permission" {
            guard pendingPermissions[id] == nil else { return }
            guard let sid = params["sessionId"]?.stringValue,
                  let prompt = activePrompts[sid], prompt.cancellation == nil,
                  let tcObj = params["toolCall"]?.objectValue,
                  let toolCallId = tcObj["toolCallId"]?.stringValue, !toolCallId.isEmpty else {
                logger.warning("Cancelling permission \(id) without an active ACP prompt and tool call")
                cancelPermission(id: id)
                return
            }
            let payload = parseToolCall(tcObj)
            var optionIds: Set<String> = []
            let options: [ACPPermissionOption] = (params["options"]?.arrayValue ?? []).compactMap { val in
                guard let o = val.objectValue,
                      let oid = o["optionId"]?.stringValue,
                      !oid.isEmpty, optionIds.insert(oid).inserted else { return nil }
                return ACPPermissionOption(optionId: oid, name: o["name"]?.stringValue ?? oid, kind: o["kind"]?.stringValue)
            }
            guard !options.isEmpty else {
                logger.warning("Cancelling permission \(id) without usable options")
                cancelPermission(id: id)
                return
            }
            let req = ACPPendingPermission(rpcId: id, sessionId: sid, toolCall: payload, options: options)
            pendingPermissions[id] = req
            NotificationHelper.shared.notifyPermissionNeeded(toolTitle: payload.title)
            eventSubject.send(.permissionRequest(req))
            return
        }

        // Unknown server request: return method-not-found error cleanly so server never hangs.
        if !writeJSON([
            "jsonrpc": "2.0",
            "id": id.wireValue,
            "error": ["code": -32601, "message": "Method not supported by iOS client: \(method)"]
        ]) {
            stop()
        }
    }

    private func handleNotification(method: String, params: [String: JSONValue]) {
        guard method == "session/update" else { return }
        let sid = params["sessionId"]?.stringValue ?? ""
        guard let update = params["update"]?.objectValue,
              let kind = update["sessionUpdate"]?.stringValue else { return }

        switch kind {
        case "agent_message_chunk":
            if let text = update["content"]?.objectValue?["text"]?.stringValue, !text.isEmpty {
                eventSubject.send(.textDelta(sessionId: sid, text: text))
            }
        case "agent_thought_chunk":
            if let text = update["content"]?.objectValue?["text"]?.stringValue, !text.isEmpty {
                eventSubject.send(.thoughtDelta(sessionId: sid, text: text))
            }
        case "tool_call":
            let tc = parseToolCall(update, isUpdate: false)
            logger.debug("tool_call id=\(tc.toolCallId) title=\(tc.title) status=\(tc.status ?? "")")
            eventSubject.send(.toolCall(sessionId: sid, payload: tc))
        case "tool_call_update":
            let tc = parseToolCall(update, isUpdate: true)
            logger.debug("tool_call_update id=\(tc.toolCallId) status=\(tc.status ?? "")")
            eventSubject.send(.toolCallUpdate(sessionId: sid, payload: tc))
        case "available_commands_update":
            let cmds: [ACPSlashCommand] = (update["availableCommands"]?.arrayValue ?? []).compactMap { val in
                guard let o = val.objectValue, let name = o["name"]?.stringValue else { return nil }
                return ACPSlashCommand(name: name, description: o["description"]?.stringValue)
            }
            eventSubject.send(.availableCommands(sessionId: sid, commands: cmds))
        case "usage_update":
            let used = update["used"]?.intValue ?? 0
            let size = update["size"]?.intValue ?? 524_288
            eventSubject.send(.usageUpdate(sessionId: sid, used: used, size: size))
        case "session_info_update":
            if let title = update["title"]?.stringValue, !title.isEmpty {
                eventSubject.send(.sessionTitleUpdate(sessionId: sid, title: title))
            }
        case "current_mode_update":
            if let modeId = update["currentModeId"]?.stringValue ?? update["modeId"]?.stringValue {
                eventSubject.send(.modeUpdate(sessionId: sid, modeId: modeId))
            }
        case "config_option_update", "config_options_update":
            let opts = parseConfigOptions(update["configOptions"]?.arrayValue ?? [])
            if !opts.isEmpty {
                eventSubject.send(.configOptionsUpdate(sessionId: sid, options: opts))
            }
        default:
            break
        }
    }

    private func handleProcessExit(_ exitCode: Int) {
        logger.warning("agy acp exited with code \(exitCode)")
        disconnect(error: ACPError.processTerminated(exitCode))
    }

    // MARK: - Parsers

    private func decodeID(_ val: JSONValue?) -> JSONRPCID? {
        switch val {
        case .int(let i): return .int(Int(i))
        case .string(let s): return .string(s)
        default: return nil
        }
    }

    private func parseSessionCreateResult(_ res: [String: JSONValue], fallbackSessionId: String? = nil) -> ACPSessionCreateResult {
        let sid = res["sessionId"]?.stringValue ?? fallbackSessionId ?? UUID().uuidString

        let modelsObj = res["models"]?.objectValue
        let availableModels: [ACPModelInfo] = (modelsObj?["availableModels"]?.arrayValue ?? []).compactMap { val in
            guard let o = val.objectValue,
                  let mid = o["modelId"]?.stringValue,
                  let name = o["name"]?.stringValue else { return nil }
            return ACPModelInfo(modelId: mid, name: name)
        }
        let currentModelId = modelsObj?["currentModelId"]?.stringValue

        let modesObj = res["modes"]?.objectValue
        let availableModes: [ACPModeInfo] = (modesObj?["availableModes"]?.arrayValue ?? []).compactMap { val in
            guard let o = val.objectValue,
                  let id = o["id"]?.stringValue,
                  let name = o["name"]?.stringValue else { return nil }
            return ACPModeInfo(id: id, name: name, description: o["description"]?.stringValue)
        }
        let currentModeId = modesObj?["currentModeId"]?.stringValue

        let configOptions = parseConfigOptions(res["configOptions"]?.arrayValue ?? [])

        var tier: ACPTierInfo?
        if let metaAgy = res["_meta"]?.objectValue?["antigravity"]?.objectValue,
           let tierObj = metaAgy["tier"]?.objectValue,
           let tName = tierObj["name"]?.stringValue {
            tier = ACPTierInfo(name: tName, id: tierObj["id"]?.stringValue, upgradeUri: tierObj["upgradeUri"]?.stringValue)
            self.tierInfo = tier
        }

        return ACPSessionCreateResult(
            sessionId: sid,
            availableModels: availableModels,
            currentModelId: currentModelId,
            availableModes: availableModes,
            currentModeId: currentModeId,
            configOptions: configOptions,
            tier: tier
        )
    }

    private func parseConfigOptions(_ arr: [JSONValue]) -> [ACPConfigOption] {
        arr.compactMap { val in
            guard let o = val.objectValue,
                  let id = o["id"]?.stringValue,
                  let name = o["name"]?.stringValue else { return nil }
            let choices: [ACPConfigChoice] = (o["options"]?.arrayValue ?? []).compactMap { cv in
                guard let co = cv.objectValue,
                      let value = co["value"]?.stringValue,
                      let cname = co["name"]?.stringValue else { return nil }
                return ACPConfigChoice(value: value, name: cname, description: co["description"]?.stringValue)
            }
            return ACPConfigOption(
                id: id,
                name: name,
                category: o["category"]?.stringValue,
                type: o["type"]?.stringValue,
                currentValue: o["currentValue"]?.stringValue,
                options: choices.isEmpty ? nil : choices
            )
        }
    }

    private func parseToolCall(_ obj: [String: JSONValue], isUpdate: Bool = false) -> ACPToolCallPayload {
        let id = obj["toolCallId"]?.stringValue ?? UUID().uuidString
        let rawName = obj["name"]?.stringValue
        let name = rawName ?? (isUpdate ? "" : "tool")
        let title = obj["title"]?.stringValue ?? (isUpdate ? "" : name)
        let kind = obj["kind"]?.stringValue ?? (isUpdate ? "" : "other")
        let status = obj["status"]?.stringValue ?? (isUpdate ? nil : "in_progress")

        var argsSummary = ""
        if let rawInput = obj["rawInput"] ?? obj["args"] {
            argsSummary = rawInput.prettyString()
        }

        var outputParts: [String] = []
        var diffOld: String?
        var diffNew: String?
        var diffPath: String?

        if let contentArr = obj["content"]?.arrayValue {
            for item in contentArr {
                guard let co = item.objectValue else { continue }
                let ctype = co["type"]?.stringValue
                if ctype == "diff" {
                    diffPath = co["path"]?.stringValue
                    diffOld = co["oldText"]?.stringValue
                    diffNew = co["newText"]?.stringValue
                } else if let inner = co["content"]?.objectValue, let t = inner["text"]?.stringValue {
                    outputParts.append(t)
                } else if let t = co["text"]?.stringValue {
                    outputParts.append(t)
                }
            }
        }
        if outputParts.isEmpty, let rawOut = obj["rawOutput"] {
            if let outStr = rawOut.objectValue?["output"]?.stringValue {
                outputParts.append(outStr)
            } else {
                outputParts.append(rawOut.prettyString())
            }
        }

        return ACPToolCallPayload(
            toolCallId: id,
            name: name,
            title: title,
            kind: kind,
            status: status,
            argsSummary: argsSummary,
            outputText: outputParts.joined(separator: "\n"),
            diffOldText: diffOld,
            diffNewText: diffNew,
            diffPath: diffPath
        )
    }

    private func extractAuthURL(from text: String) -> URL? {
        guard text.contains("accounts.google.com") || text.contains("antigravity.google") else { return nil }
        let tokens = text.components(separatedBy: .whitespacesAndNewlines)
        for tok in tokens where tok.hasPrefix("https://") {
            if let u = URL(string: tok) { return u }
        }
        return nil
    }
}

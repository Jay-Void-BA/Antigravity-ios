import Foundation

private struct TestFailure: Error {
    let description: String
}

@main
@MainActor
struct ACPRegression {
    static func main() async throws {
        try await testHistoryLoading()
        try await testACPTurns()
        try await testStreamTurn()
        try await testFileMentions()
        try await testConversationSearch()
        try await testTranscriptWrites()
        try testChatRenderingInputs()
        try await testJSONLineDecoding()
        print("Default agent launch, ACP approval, streaming, storage, and chat rendering input checks passed")
    }

    private static func testHistoryLoading() async throws {
        let store = ChatStore.shared
        let session = store.createSession()
        let original = ChatMessage(role: .user, text: "Keep my previous conversation")
        store.saveMessages([original], for: session.id)
        let saveCount = store.transcriptSaveCount
        let vm = ChatViewModelStore.shared.viewModel(for: session.id)
        vm.inputText = "My next question"
        vm.sendMessage()
        vm.checkpointNow()
        try require(vm.isLoadingHistory && !vm.isStreaming && vm.inputText == "My next question",
                    "Sending during the first read discarded the draft or started a turn early")
        try require(store.transcriptSaveCount == saveCount, "The loading state replaced the saved transcript")

        try await waitFor("restore the transcript") { !vm.isLoadingHistory }
        try require(vm.messages == [original] && vm.inputText == "My next question", "The saved transcript or draft was lost")
        vm.checkpointNow()
        try require(store.transcriptSaveCount == saveCount, "Loading an unchanged conversation queued a rewrite")
    }

    private static func testACPTurns() async throws {
        let store = ChatStore.shared
        let first = ChatViewModelStore.shared.viewModel(for: store.createSession().id)
        let second = ChatViewModelStore.shared.viewModel(for: store.createSession().id)
        try await waitFor("prepare new conversations") { !first.isLoadingHistory && !second.isLoadingHistory }
        first.changeWorkspace("/root/first")
        second.changeWorkspace("/root/second")

        let attachment = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("hello".utf8).write(to: attachment)
        defer { try? FileManager.default.removeItem(at: attachment) }
        first.pendingAttachments = [
            .init(fileName: "test.txt", mimeType: "text/plain", localPath: attachment.path, isImage: false),
            .init(fileName: "test.png", mimeType: "image/png", localPath: attachment.path, isImage: true)
        ]
        first.inputText = "Run printf"
        second.inputText = "Run pwd"
        first.sendMessage()
        second.sendMessage()

        try await waitFor("start ACP") { ISHInteractiveProcess.launched.count == 1 }
        let process = ISHInteractiveProcess.launched[0]
        try require(process.executable == "/usr/local/bin/agy" && process.arguments == ["acp"], "ACP default must use the official built-in agent")
        try await waitFor("initialize request") { process.sent.contains { $0["method"] as? String == "initialize" } }
        try reply(to: request(process, "initialize"), with: ["protocolVersion": 1], on: process)
        try await waitFor("two session/new requests") { requests(process, "session/new").count == 2 }
        try require(ISHInteractiveProcess.launched.count == 1, "Concurrent startup launched more than one ACP process")
        for message in requests(process, "session/new") {
            let params = message["params"] as? [String: Any] ?? [:]
            try require(
                Set(params.keys) == ["cwd", "mcpServers"] && (params["mcpServers"] as? [[String: Any]])?.isEmpty == true,
                "Unexpected settings in a default ACP session"
            )
            let cwd = params["cwd"] as? String
            try reply(to: message, with: ["sessionId": cwd == "/root/first" ? "first" : "second"], on: process)
        }
        try await waitFor("two prompt requests") { requests(process, "session/prompt").count == 2 }
        let firstPrompt = try request(process, "session/prompt", session: "first")
        let secondPrompt = try request(process, "session/prompt", session: "second")
        let blocks = (firstPrompt["params"] as? [String: Any])?["prompt"] as? [[String: Any]]
        try require(blocks?.compactMap { $0["type"] as? String } == ["resource", "image", "text"], "Prompt attachments were lost")
        let attachmentResource = blocks?.first?["resource"] as? [String: String]
        try require(attachmentResource == ["uri": "file://test.txt", "text": "hello"], "Embedded text attachment changed")
        try require(blocks?[1]["data"] as? String == "aGVsbG8=", "Image attachment was encoded incorrectly")
        try require(blocks?.last?["text"] as? String == "Run printf", "A fresh ACP session modified the user prompt")

        try permission(id: "orphan", session: "unknown", on: process)
        try permission(id: "empty", session: "first", options: [], on: process)
        try require(outcome(process, id: "orphan")?["outcome"] == "cancelled", "Unknown session was left waiting")
        try require(outcome(process, id: "empty")?["outcome"] == "cancelled", "Empty options produced a card with no buttons")

        let thoughtChunk = "thinking 👩🏽‍💻\n"
        for _ in 0..<160 {
            try update(session: "first", kind: "agent_thought_chunk", fields: ["content": ["text": thoughtChunk]], on: process)
        }
        try require(first.messages.last?.blocks.isEmpty == true, "The burst updated the transcript before the batch was flushed")

        try permission(id: 42, session: "first", on: process)
        try permission(id: 42, session: "first", on: process)
        try permission(id: "42", session: "second", on: process)
        try require(NotificationHelper.shared.permissions.count == 2, "Duplicate or unusable permissions triggered notifications")
        try require(first.pendingPermissions.count == 1 && second.pendingPermissions.count == 1, "Approval routed to the wrong chat")
        try require(
            first.messages.last?.blocks.first?.content == String(repeating: thoughtChunk, count: 160),
            "Permission appeared before the buffered reasoning was published"
        )
        try require(store.pendingApprovalSessionIds == [first.sessionId, second.sessionId], "Sidebar approval badges were not set")
        try require(ChatViewModelStore.shared.viewModel(for: first.sessionId) === first, "Navigating away lost the approval")
        let allow = first.pendingPermissions[0]
        let deny = second.pendingPermissions[0]
        let fake = ACPPermissionOption(optionId: "unoffered", name: "Unoffered", kind: nil)
        first.respondPermission(allow, option: fake)
        try require(first.pendingPermissions.count == 1, "An unoffered option cleared the card")
        first.respondPermission(allow, option: allow.options[0])
        second.respondPermission(deny, option: deny.options[1])
        try require(outcome(process, id: 42)?["optionId"] == "allow", "Allow did not return the numeric request ID")
        try require(outcome(process, id: "42")?["optionId"] == "deny", "Deny did not return the string request ID")
        try require(store.pendingApprovalSessionIds.isEmpty, "Resolved approvals left sidebar badges")

        try update(session: "first", kind: "plan", fields: [
            "entries": [
                ["content": "Inspect repo", "status": "completed"],
                ["content": "Ship fix", "status": "in_progress"]
            ]
        ], on: process)
        try require(first.planSteps.map(\.title) == ["Inspect repo", "Ship fix"] &&
                    first.planSteps.map(\.status) == [.done, .inProgress],
                    "ACP plan update did not update live steps")

        try update(session: "first", kind: "tool_call", fields: [
            "toolCallId": "steps-1", "name": "update_steps", "title": "Update steps",
            "rawInput": ["steps": [
                ["title": "Inspect repo", "status": "done"],
                ["title": "Ship fix", "status": "done"]
            ]]
        ], on: process)
        try update(session: "first", kind: "tool_call_update", fields: [
            "toolCallId": "steps-1", "status": "completed"
        ], on: process)
        try require(first.planSteps.map(\.status) == [.done, .done] &&
                    !first.messages.last!.blocks.contains { $0.toolCallId == "steps-1" },
                    "update_steps tool call did not sync steps cleanly")

        let notificationsBeforeAutoAllow = NotificationHelper.shared.permissions.count
        AppSettings.shared.autoSkipPermissions = true
        try permission(id: "auto-allow-1", session: "first", on: process)
        try require(outcome(process, id: "auto-allow-1")?["optionId"] == "allow" &&
                    first.pendingPermissions.isEmpty &&
                    NotificationHelper.shared.permissions.count == notificationsBeforeAutoAllow,
                    "Auto-allow did not immediately approve incoming permission")
        try permission(id: "reject-only", session: "first", options: [
            ["optionId": "deny", "name": "Deny", "kind": "reject_once"]
        ], on: process)
        try require(first.pendingPermissions.count == 1, "Auto-allow approved a reject-only request")
        try require(AntigravityACPClient.shared.respondPendingPermission(idKey: "reject-only", allow: false),
                    "Notification deny action failed to respond to pending permission")
        try require(outcome(process, id: "reject-only")?["optionId"] == "deny" &&
                    first.pendingPermissions.isEmpty,
                    "Notification deny action did not clear pending permission")
        AppSettings.shared.autoSkipPermissions = false

        try permission(id: "approve-existing", session: "first", on: process)
        try require(first.pendingPermissions.count == 1 &&
                    LiveActivityManager.shared.activePhases[first.sessionId] == "approval",
                    "Pending permission did not transition Live Activity to approval phase")
        AntigravityACPClient.shared.approvePendingPermissions()
        try require(outcome(process, id: "approve-existing")?["optionId"] == "allow" &&
                    first.pendingPermissions.isEmpty &&
                    store.pendingApprovalSessionIds.isEmpty &&
                    LiveActivityManager.shared.activePhases[first.sessionId] == "running",
                    "approvePendingPermissions did not resolve waiting approvals")

        try update(session: "first", kind: "tool_call", fields: [
            "toolCallId": "command", "title": "printf", "rawInput": ["command": "printf"], "kind": "execute"
        ], on: process)
        let commandOutput = String(repeating: "command returned\n𠮷🚀\n", count: 24_000)
        try update(session: "first", kind: "tool_call_update", fields: [
            "toolCallId": "command", "status": "completed",
            "content": [["type": "content", "content": ["type": "text", "text": commandOutput]]]
        ], on: process)
        try update(session: "first", kind: "tool_call_update", fields: [
            "toolCallId": "command", "content": [["type": "diff", "path": "/root/first/out.txt", "newText": "result"]]
        ], on: process)
        let chunks = ["done", " with ", "👋🏼", "\n"]
        for chunk in chunks {
            try update(session: "first", kind: "agent_message_chunk", fields: ["content": ["text": chunk]], on: process)
        }
        try await waitFor("publish the full text batch") { first.messages.last?.blocks.last?.content == chunks.joined() }
        let textBlockId = first.messages.last?.blocks.last?.id
        try update(session: "first", kind: "agent_message_chunk", fields: ["content": ["text": "checkpoint"]], on: process)
        first.checkpointNow()
        try require(
            store.savedMessages(for: first.sessionId).last?.blocks.last?.content == chunks.joined() + "checkpoint",
            "Immediate checkpoint lost pending text"
        )
        try update(session: "first", kind: "agent_message_chunk", fields: ["content": ["text": "!"]], on: process)
        try reply(to: firstPrompt, with: ["stopReason": "end_turn", "usage": ["inputTokens": 7]], on: process)
        try reply(to: secondPrompt, with: ["stopReason": "end_turn"], on: process)
        try await waitFor("finish both ACP turns") { !first.isStreaming && !second.isStreaming }
        let output = first.messages.last?.blocks.first { $0.kind == .toolCall }
        try require(output?.toolStatus == "completed" && output?.toolOutput == commandOutput, "Partial tool update lost status or output")
        try require(output?.diffNewText == "result" && output?.toolTitle == "printf", "Tool details or diff were lost")
        try require(first.messages.last?.blocks.map(\.kind) == [.thinking, .toolCall, .text], "Streamed blocks arrived out of order")
        try require(first.messages.last?.blocks.last?.id == textBlockId, "Chunk batches replaced the active block ID")
        try require(first.messages.last?.blocks.last?.content == chunks.joined() + "checkpoint!", "Turn completion lost pending text")
        try require(first.session.totalInputTokens == 7, "Usage was lost")
        try require(store.savedMessages(for: first.sessionId) == first.messages, "Final command output was not checkpointed")
        let savesBefore = store.transcriptSaveCount
        ChatViewModelStore.shared.checkpointAllActive()
        ChatViewModelStore.shared.checkpointAllActive()
        try require(store.transcriptSaveCount == savesBefore, "Repeated checkpoints saved unchanged conversations")

        first.inputText = "Cancel this turn"
        first.sendMessage()
        try await waitFor("cancellable prompt") { requests(process, "session/prompt").count == 3 }
        try permission(id: "cancel-me", session: "first", on: process)
        try update(session: "first", kind: "agent_message_chunk", fields: ["content": ["text": "Partial reply"]], on: process)
        first.stopStreaming()
        try require(requests(process, "session/cancel").count == 1, "Stop did not notify agy")
        try require(outcome(process, id: "cancel-me")?["outcome"] == "cancelled", "Stop left a pending approval unanswered")
        try permission(id: "late", session: "first", on: process)
        try require(outcome(process, id: "late")?["outcome"] == "cancelled", "Late approval appeared after Stop")
        try reply(to: requests(process, "session/prompt")[2], with: ["stopReason": "cancelled"], on: process)
        try await waitFor("cancelled turn to finish") { !first.isStreaming }
        try require(store.pendingApprovalSessionIds.isEmpty, "Cancellation left a sidebar badge")
        try require(
            store.savedMessages(for: first.sessionId).last?.blocks.last?.content == "Partial reply",
            "Cancellation lost the already received text"
        )

        first.inputText = "Handle a lost permission reply"
        first.sendMessage()
        try await waitFor("fourth prompt") { requests(process, "session/prompt").count == 4 }
        try permission(id: "failed-write", session: "first", on: process)
        let failed = first.pendingPermissions[0]
        process.acceptsWrites = false
        first.respondPermission(failed, option: failed.options[0])
        try await waitFor("failed write to finish") { !first.isStreaming }
        try require(first.errorBanner != nil && first.pendingPermissions.isEmpty, "Failed write left the turn waiting")

        first.inputText = "Reconnect and restore"
        first.sendMessage()
        try await waitFor("replace ACP process") { ISHInteractiveProcess.launched.count == 2 }
        let replacement = ISHInteractiveProcess.launched[1]
        try await waitFor("replacement initialize") { !requests(replacement, "initialize").isEmpty }
        process.exit(1)
        try reply(to: request(replacement, "initialize"), with: ["protocolVersion": 1], on: replacement)
        try await waitFor("restore saved session") { !requests(replacement, "session/load").isEmpty }
        try reply(to: request(replacement, "session/load"), with: [:], on: replacement)
        try await waitFor("restored prompt") { !requests(replacement, "session/prompt").isEmpty }
        try permission(id: "exit", session: "first", on: replacement)
        replacement.exit(1)
        try await waitFor("process exit") { !first.isStreaming }
        try require(first.pendingPermissions.isEmpty && store.pendingApprovalSessionIds.isEmpty, "Process exit left approval state")
    }

    private static func testStreamTurn() async throws {
        AppSettings.shared.engineTransport = .streamJSON
        defer { AppSettings.shared.engineTransport = .acp }
        let chat = ChatViewModel(sessionId: ChatStore.shared.createSession().id)
        try await waitFor("prepare the headless conversation") { !chat.isLoadingHistory }
        chat.inputText = "Run pwd"
        chat.sendMessage()
        try await waitFor("start stream-JSON") { ISHInteractiveProcess.launched.count == 3 }
        let process = ISHInteractiveProcess.launched[2]
        try require(process.executable == "/usr/local/bin/agy" &&
                    Array(process.arguments.prefix(4)) == ["-p", "Run pwd", "--output-format", "stream-json"],
                    "Headless transport command or prompt changed")
        try require(!process.arguments.dropFirst(2).contains { $0 == "--agent" || $0.hasPrefix("--agent=") },
                    "A fresh headless session selected a custom agent")
        try process.emit(["event": "init", "conversation_id": "stream-session"])
        try process.emit(["event": "step_update", "step_update": [
            "step_type": "tool", "step_index": 1, "tool_name": "run_command", "state": "DONE",
            "tool_info": ["output": "/root/workspace"]
        ]])
        try process.emitBatch([
            ["event": "step_update", "step_update": ["step_type": "agent_response", "text_delta": "done"]],
            ["event": "result", "result": ["status": "SUCCESS", "usage": ["output_tokens": 3]]],
            ["event": "step_update", "step_update": ["step_type": "agent_response", "text_delta": "late"]]
        ])
        process.exit(0)
        try require(!chat.isStreaming && chat.session.acpSessionId == "stream-session", "Headless turn did not finish")
        try require(chat.messages.last?.blocks.first?.toolOutput == "/root/workspace", "Headless tool output was lost")
        try require(chat.messages.last?.blocks.last?.content == "done", "Headless turn lost its buffered reply")
        try require(chat.session.totalOutputTokens == 3, "Headless result was lost or applied twice")
    }

    private static func testFileMentions() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let data = workspace.appendingPathComponent("data")
        let sources = data.appendingPathComponent("Sources")
        let alias = workspace.appendingPathComponent("workspace-link")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: data)
        try Data().write(to: sources.appendingPathComponent("Résumé.swift".decomposedStringWithCanonicalMapping))
        try Data().write(to: data.appendingPathComponent(".Résumé.swift"))

        let chat = ChatViewModel(sessionId: ChatStore.shared.createSession().id)
        chat.changeWorkspace(alias.path)
        chat.inputText = "@unused"
        chat.onInputChanged(chat.inputText)
        chat.inputText = "@résUMÉ"
        chat.onInputChanged(chat.inputText)
        try await waitFor("show the newest mention search") { chat.showMentionMenu }
        try require(chat.mentionFiles == ["Sources/Résumé.swift"], "Mention search lost a path or included a hidden file")
        chat.applyMentionFile("Sources/Résumé.swift")
        try require(chat.inputText == "@Sources/Résumé.swift " && !chat.showMentionMenu, "Mention selection changed")
    }

    private static func testConversationSearch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let title = ChatSession(title: "Paths in İSTANBUL")
        let history = ChatSession(title: "Archived chat")
        let sessions = [title, history]
        let file = directory.appendingPathComponent("\(history.id).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let toolLog = "tool output only" + String(repeating: "x", count: 9 * 1024 * 1024)
        let transcript = SessionTranscript(sessionId: history.id, messages: [
            ChatMessage(role: .assistant, blocks: [
                ChatBlock(kind: .thinking, content: "Look up the directory"),
                ChatBlock(kind: .toolCall, content: "Read notes", toolOutput: toolLog),
                ChatBlock(kind: .text, content: "👩🏽‍💻 İSTANBUL\nstatus")
            ])
        ])
        try encoder.encode(transcript).write(to: file, options: .atomic)

        let searcher = ConversationSearch()
        let hits = await searcher.search(query: " i\u{0307}stanbul ", sessions: sessions, directory: directory, revisions: [:])
        try require(hits.map(\.id) == sessions.map(\.id), "Search lost a title, transcript match, or session order")
        try require(hits.first?.snippet == nil && hits.last?.snippet == "👩🏽‍💻 İSTANBUL status", "Search misaligned a Unicode snippet")
        let toolHits = await searcher.search(query: "tool output only", sessions: sessions, directory: directory, revisions: [:])
        try require(toolHits.isEmpty, "Search included fields outside the existing scope")

        let replacement = SessionTranscript(sessionId: history.id, messages: [ChatMessage(role: .user, text: "Fresh context")])
        try encoder.encode(replacement).write(to: file, options: .atomic)
        let replacements = await searcher.search(
            query: "fresh context", sessions: sessions, directory: directory, revisions: [history.id: 1]
        )
        try require(replacements.first?.snippet == "Fresh context", "Search reused a stale transcript after an atomic save")
    }

    private static func testTranscriptWrites() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let files = TranscriptFiles(directory: directory)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let legacy = ChatMessage(role: .user, text: "Archived record", timestamp: timestamp)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(SessionTranscript(sessionId: "archive", messages: [legacy]))
            .write(to: directory.appendingPathComponent("archive.json"))
        try require(files.loadMessages(for: "archive") == [legacy], "Existing transcript could not be opened")

        let blocked = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        files.save([legacy], for: "blocker") { _ in
            blocked.signal()
            _ = resume.wait(timeout: .now() + 5)
        }
        defer {
            resume.signal()
            files.flush()
        }
        try require(blocked.wait(timeout: .now() + 2) == .success, "Transcript writer did not start")

        let writes = DispatchSemaphore(value: 0)
        var newest: [ChatMessage] = []
        for n in 0..<12 {
            newest = [ChatMessage(role: .assistant, blocks: [ChatBlock(kind: .text, content: "Reply \(n) 👋")], timestamp: timestamp)]
            files.save(newest, for: "archive") { result in
                if case .success = result { writes.signal() }
            }
        }
        files.save([legacy], for: "deleted") { _ in }
        files.remove(["deleted"])
        files.save([legacy], for: "cleared") { _ in }
        files.save([], for: "cleared") { _ in }
        try require(files.loadMessages(for: "archive") == newest, "Reopening missed the queued checkpoint")
        let markdown = await files.exportMarkdown(for: ChatSession(id: "archive", title: "Build notes"))
        try require(markdown.hasPrefix("# Build notes\n") && markdown.hasSuffix("## Antigravity\nReply 11 👋\n"),
                    "Markdown export missed the newest queued reply")

        resume.signal()
        files.flush()
        try require(writes.wait(timeout: .now()) == .success, "The newest checkpoint was not written")
        try require(writes.wait(timeout: .now()) == .timedOut, "Superseded checkpoints reached disk")
        try require(files.loadMessages(for: "archive") == newest, "The written transcript was stale")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let cleared = try decoder.decode(SessionTranscript.self, from: Data(contentsOf: directory.appendingPathComponent("cleared.json")))
        try require(cleared.messages.isEmpty, "A queued checkpoint restored a cleared transcript")
        try require(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("deleted.json").path),
                    "A queued checkpoint recreated a deleted transcript")

        let missing = directory.appendingPathComponent("retry", isDirectory: true)
        let retryFiles = TranscriptFiles(directory: missing)
        let attempt = DispatchSemaphore(value: 0)
        retryFiles.save(newest, for: "retry") { _ in attempt.signal() }
        try require(attempt.wait(timeout: .now() + 2) == .success, "Initial write did not finish")
        try require(retryFiles.loadMessages(for: "retry") == newest, "An unsuccessful write dropped the pending transcript")
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: false)
        retryFiles.flush()
        try require(TranscriptFiles(directory: missing).loadMessages(for: "retry") == newest, "Flush did not retry a failed write")
    }

    private static func testChatRenderingInputs() throws {
        let markdown = " Intro **text** \n\n## 中文\n > First quote\n> 🚀\n---\n ``` swift\n\nlet value = 1  \n```\nTail"
        try require(MarkdownBlock.parse(markdown) == [
            .prose("Intro **text**"),
            .heading(level: 2, text: "中文"),
            .quote("First quote\n🚀"),
            .divider,
            .code(language: "swift", content: "\nlet value = 1  "),
            .prose("Tail"),
        ], "Optimized Markdown parsing changed block content or order")
        try require(
            MarkdownBlock.parse("```sh\nprintf ok\n") == [.code(language: "sh", content: "printf ok\n")],
            "An unfinished streaming code fence lost text"
        )
        let log = "\n  Step one\nStep two 🚀\n" + String(repeating: "Build succeeded.\n", count: 10_000)
        let block = ChatBlock(kind: .toolCall, toolOutput: log)
        let preview = block.toolOutputPreview ?? ""
        try require(preview.hasPrefix("Step one Step two 🚀 ") && preview.unicodeScalars.count <= 512,
                    "Tool output preview is unreadable or processes too much text")
        try require(block.toolOutput == log, "Preview changed the full tool output")
    }

    private static func testJSONLineDecoding() async throws {
        let decoder = JSONDecoder()
        let body = #"{"id":"007","values":[true,1,1.5,null,"你好",{"n":9007199254740993}]}"#
        let expected: [String: JSONValue] = [
            "id": .string("007"),
            "values": .array([.bool(true), .int(1), .double(1.5), .null, .string("你好"),
                              .object(["n": .int(9_007_199_254_740_993)])]),
        ]
        try require(JSONProcessOutput.decodeObject(from: Data(body.utf8), using: decoder) == expected,
                    "Stream JSON changed string IDs, flags, numbers, or nested content")
        try require(JSONProcessOutput.decodeObject(from: Data("\t \(body) \u{00a0}".utf8), using: decoder) == expected,
                    "Padded JSON lines are no longer accepted")
        try require(JSONProcessOutput.decodeObject(from: Data("[{}]".utf8), using: decoder) == nil &&
                    JSONProcessOutput.decodeObject(from: Data("{\n".utf8), using: decoder) == nil,
                    "Unsupported pipe lines were accepted as messages")
        let latin1 = Data([123, 34, 115, 34, 58, 34, 233, 34, 125]) // {"s":"é"} in Latin-1
        try require(JSONProcessOutput.decodeObject(from: latin1, using: decoder) == ["s": .string("é")],
                    "Latin-1 pipe output lost its fallback encoding")

        var messages: [[String: JSONValue]] = []
        var diagnostics: [String] = []
        let prepare = JSONProcessOutput.prepare(
            onMessage: { messages.append($0) },
            onStderr: { diagnostics.append($0) }
        )
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let stdout = prepare([Data(body.utf8), Data("ignored".utf8), latin1], false)
                let stderr = prepare([Data(), Data(" diagnostic \r".utf8)], true)
                DispatchQueue.main.async {
                    stdout?()
                    stderr?()
                    done.resume()
                }
            }
        }
        try require(messages == [expected, ["s": .string("é")]] && diagnostics == ["diagnostic"],
                    "Background preparation lost the order of messages or diagnostics")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw TestFailure(description: message) }
    }

    private static func waitFor(_ description: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw TestFailure(description: "Timed out waiting to \(description)")
    }

    private static func requests(_ process: ISHInteractiveProcess, _ method: String) -> [[String: Any]] {
        process.sent.filter { $0["method"] as? String == method }
    }

    private static func request(_ process: ISHInteractiveProcess, _ method: String, session: String? = nil) throws -> [String: Any] {
        guard let message = requests(process, method).first(where: {
            session == nil || ($0["params"] as? [String: Any])?["sessionId"] as? String == session
        }) else { throw TestFailure(description: "Missing \(method) request") }
        return message
    }

    private static func reply(to request: [String: Any], with result: [String: Any], on process: ISHInteractiveProcess) throws {
        guard let id = request["id"] else { throw TestFailure(description: "Missing request ID") }
        try process.emit(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func permission(
        id: Any, session: String, options: [[String: String]] = [
            ["optionId": "allow", "name": "Allow once", "kind": "allow_once"],
            ["optionId": "deny", "name": "Deny", "kind": "reject_once"]
        ], on process: ISHInteractiveProcess
    ) throws {
        try process.emit(["jsonrpc": "2.0", "id": id, "method": "session/request_permission", "params": [
            "sessionId": session, "toolCall": ["toolCallId": "command", "title": "Shell command"], "options": options
        ]])
    }

    private static func outcome<ID: Equatable>(_ process: ISHInteractiveProcess, id: ID) -> [String: String]? {
        let reply = process.sent.last { $0["method"] == nil && $0["id"] as? ID == id }
        return (reply?["result"] as? [String: Any])?["outcome"] as? [String: String]
    }

    private static func update(session: String, kind: String, fields: [String: Any], on process: ISHInteractiveProcess) throws {
        var update = fields
        update["sessionUpdate"] = kind
        try process.emit(["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": session, "update": update]])
    }
}

import Foundation

private struct TestFailure: Error {
    let description: String
}

@main
@MainActor
struct ACPRegression {
    static func main() async throws {
        try await testACPTurns()
        try await testStreamTurn()
        print("ACP approval, command output, cancellation, reconnect, and stream-JSON checks passed")
    }

    private static func testACPTurns() async throws {
        let store = ChatStore.shared
        let first = ChatViewModelStore.shared.viewModel(for: store.createSession().id)
        let second = ChatViewModelStore.shared.viewModel(for: store.createSession().id)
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
        try await waitFor("initialize request") { process.sent.contains { $0["method"] as? String == "initialize" } }
        try reply(to: request(process, "initialize"), with: ["protocolVersion": 1], on: process)
        try await waitFor("two session/new requests") { requests(process, "session/new").count == 2 }
        try require(ISHInteractiveProcess.launched.count == 1, "Concurrent startup launched more than one ACP process")
        for message in requests(process, "session/new") {
            let cwd = (message["params"] as? [String: Any])?["cwd"] as? String
            try reply(to: message, with: ["sessionId": cwd == "/root/first" ? "first" : "second"], on: process)
        }
        try await waitFor("two prompt requests") { requests(process, "session/prompt").count == 2 }
        let firstPrompt = try request(process, "session/prompt", session: "first")
        let secondPrompt = try request(process, "session/prompt", session: "second")
        let blocks = (firstPrompt["params"] as? [String: Any])?["prompt"] as? [[String: Any]]
        try require(blocks?.compactMap { $0["type"] as? String } == ["resource", "image", "text"], "Prompt attachments were lost")

        try permission(id: "orphan", session: "unknown", on: process)
        try permission(id: "empty", session: "first", options: [], on: process)
        try require(outcome(process, id: "orphan")?["outcome"] == "cancelled", "Unknown session was left waiting")
        try require(outcome(process, id: "empty")?["outcome"] == "cancelled", "Empty options produced a card with no buttons")

        try permission(id: 42, session: "first", on: process)
        try permission(id: 42, session: "first", on: process)
        try permission(id: "42", session: "second", on: process)
        try require(NotificationHelper.shared.permissions.count == 2, "Duplicate or unusable permissions triggered notifications")
        try require(first.pendingPermissions.count == 1 && second.pendingPermissions.count == 1, "Approval routed to the wrong chat")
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

        try update(session: "first", kind: "agent_thought_chunk", fields: ["content": ["text": "thinking"]], on: process)
        try update(session: "first", kind: "tool_call", fields: [
            "toolCallId": "command", "title": "printf", "rawInput": ["command": "printf"], "kind": "execute"
        ], on: process)
        try update(session: "first", kind: "tool_call_update", fields: [
            "toolCallId": "command", "status": "completed",
            "content": [["type": "content", "content": ["type": "text", "text": "command returned\n𠮷"]]]
        ], on: process)
        try update(session: "first", kind: "tool_call_update", fields: [
            "toolCallId": "command", "content": [["type": "diff", "path": "/root/first/out.txt", "newText": "result"]]
        ], on: process)
        try update(session: "first", kind: "agent_message_chunk", fields: ["content": ["text": "done"]], on: process)
        try reply(to: firstPrompt, with: ["stopReason": "end_turn", "usage": ["inputTokens": 7]], on: process)
        try reply(to: secondPrompt, with: ["stopReason": "end_turn"], on: process)
        try await waitFor("finish both ACP turns") { !first.isStreaming && !second.isStreaming }
        let output = first.messages.last?.blocks.first { $0.kind == .toolCall }
        try require(output?.toolStatus == "completed" && output?.toolOutput == "command returned\n𠮷", "Partial tool update lost status or output")
        try require(output?.diffNewText == "result" && output?.toolTitle == "printf", "Tool details or diff were lost")
        try require(first.messages.last?.blocks.map(\.kind) == [.thinking, .toolCall, .text], "Streamed blocks arrived out of order")
        try require(first.session.totalInputTokens == 7, "Usage was lost")
        try require(store.loadMessages(for: first.sessionId) == first.messages, "Final command output was not checkpointed")

        first.inputText = "Cancel this turn"
        first.sendMessage()
        try await waitFor("cancellable prompt") { requests(process, "session/prompt").count == 3 }
        try permission(id: "cancel-me", session: "first", on: process)
        first.stopStreaming()
        try require(requests(process, "session/cancel").count == 1, "Stop did not notify agy")
        try require(outcome(process, id: "cancel-me")?["outcome"] == "cancelled", "Stop left a pending approval unanswered")
        try permission(id: "late", session: "first", on: process)
        try require(outcome(process, id: "late")?["outcome"] == "cancelled", "Late approval appeared after Stop")
        try reply(to: requests(process, "session/prompt")[2], with: ["stopReason": "cancelled"], on: process)
        try await waitFor("cancelled turn to finish") { !first.isStreaming }
        try require(store.pendingApprovalSessionIds.isEmpty, "Cancellation left a sidebar badge")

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
        chat.inputText = "Run pwd"
        chat.sendMessage()
        try await waitFor("start stream-JSON") { ISHInteractiveProcess.launched.count == 3 }
        let process = ISHInteractiveProcess.launched[2]
        try require(process.arguments.contains("stream-json"), "Headless transport arguments changed")
        try process.emit(["event": "init", "conversation_id": "stream-session"])
        try process.emit(["event": "step_update", "step_update": [
            "step_type": "tool", "step_index": 1, "tool_name": "run_command", "state": "DONE",
            "tool_info": ["output": "/root/workspace"]
        ]])
        try process.emit(["event": "step_update", "step_update": ["step_type": "agent_response", "text_delta": "done"]])
        try process.emit(["event": "result", "result": ["status": "SUCCESS", "usage": ["output_tokens": 3]]])
        process.exit(0)
        try require(!chat.isStreaming && chat.session.acpSessionId == "stream-session", "Headless turn did not finish")
        try require(chat.messages.last?.blocks.first?.toolOutput == "/root/workspace", "Headless tool output was lost")
        try require(chat.session.totalOutputTokens == 3, "Headless result was lost or applied twice")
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

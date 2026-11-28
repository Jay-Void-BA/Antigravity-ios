//
//  AntigravityStreamClient.swift
//  Antigravity for iOS — Headless NDJSON stream-json engine (`agy --input-format stream-json --output-format stream-json`)
//

import Foundation

@MainActor
final class AntigravityStreamClient {
    private let logger = AppLogger(category: "StreamJSON")
    private var activeProcess: ISHInteractiveProcess?

    func runTurn(
        prompt: String,
        cwd: String,
        conversationId: String?,
        modelSlug: String?,
        effort: String?,
        mode: String?,
        onConversationId: @escaping (String) -> Void,
        onTextDelta: @escaping (String) -> Void,
        onToolStep: @escaping (ACPToolCallPayload) -> Void,
        onComplete: @escaping (Result<ACPPromptResult, Error>) -> Void
    ) {
        let proc = ISHInteractiveProcess()
        activeProcess = proc

        var args = ["-p", prompt, "--output-format", "stream-json"]
        if let cid = conversationId, !cid.isEmpty {
            args.append(contentsOf: ["--conversation", cid])
        }
        if let modelSlug, !modelSlug.isEmpty {
            args.append(contentsOf: ["--model", modelSlug])
        }
        if let effort, !effort.isEmpty {
            args.append(contentsOf: ["--effort", effort])
        }
        if let mode, !mode.isEmpty, mode != "default" {
            args.append(contentsOf: ["--mode", mode])
        }
        if AppSettings.shared.autoSkipPermissions {
            args.append("--dangerously-skip-permissions")
        }

        var didFinish = false
        var stderrLines: [String] = []
        let env = AntigravityManager.shared.buildExecutionEnvironment()

        let ok = proc.start(
            withExecutable: "/usr/local/bin/agy",
            arguments: args,
            workingDirectory: cwd,
            environment: env,
            lineCallback: { [weak self] line, isStdErr in
                MainActor.assumeIsolated {
                    guard !didFinish else { return }
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    if isStdErr {
                        stderrLines.append(trimmed)
                        self?.logger.debug("[stream stderr] \(trimmed)")
                        return
                    }
                    guard trimmed.hasPrefix("{"),
                          let data = trimmed.data(using: .utf8),
                          let json = try? JSONDecoder().decode(JSONValue.self, from: data),
                          let root = json.objectValue,
                          let event = root["event"]?.stringValue else { return }

                    switch event {
                    case "init":
                        if let cid = root["conversation_id"]?.stringValue {
                            onConversationId(cid)
                        }
                    case "step_update":
                        guard let step = root["step_update"]?.objectValue else { return }
                        if let cid = step["conversation_id"]?.stringValue { onConversationId(cid) }
                        let stepType = step["step_type"]?.stringValue ?? ""
                        if stepType == "agent_response", let delta = step["text_delta"]?.stringValue, !delta.isEmpty {
                            onTextDelta(delta)
                        } else if stepType == "tool" {
                            let idx = step["step_index"]?.intValue ?? 0
                            let tinfo = step["tool_info"]?.objectValue
                            let tname = step["tool_name"]?.stringValue ?? tinfo?["name"]?.stringValue ?? "tool"
                            let state = step["state"]?.stringValue == "DONE" ? "completed" : "in_progress"
                            let paramsStr = tinfo?["parameters"]?.prettyString() ?? ""
                            let outStr = tinfo?["output"]?.stringValue ?? tinfo?["error"]?.objectValue?["message"]?.stringValue ?? ""
                            onToolStep(ACPToolCallPayload(
                                toolCallId: "step-\(idx)-\(tname)",
                                name: tname,
                                title: tname,
                                kind: tname.contains("command") ? "execute" : "other",
                                status: state,
                                argsSummary: paramsStr,
                                outputText: outStr
                            ))
                        }
                    case "result":
                        guard !didFinish else { return }
                        didFinish = true
                        let res = root["result"]?.objectValue ?? [:]
                        if let cid = res["conversation_id"]?.stringValue { onConversationId(cid) }
                        let status = res["status"]?.stringValue ?? "SUCCESS"
                        if status == "ERROR" {
                            let errMsg = res["error"]?.stringValue ?? stderrLines.joined(separator: "\n")
                            onComplete(.failure(ACPError.rpcError(code: 1, message: errMsg)))
                        } else {
                            let u = res["usage"]?.objectValue
                            let usage = u.map {
                                ACPUsage(
                                    inputTokens: $0["input_tokens"]?.intValue ?? 0,
                                    outputTokens: $0["output_tokens"]?.intValue ?? 0,
                                    cachedReadTokens: $0["cache_read_tokens"]?.intValue ?? 0,
                                    cachedWriteTokens: 0,
                                    thoughtTokens: $0["thinking_tokens"]?.intValue ?? 0,
                                    totalTokens: $0["total_tokens"]?.intValue ?? 0
                                )
                            }
                            onComplete(.success(ACPPromptResult(stopReason: status.lowercased(), usage: usage)))
                        }
                    default:
                        break
                    }
                }
            },
            exitCallback: { exitCode in
                MainActor.assumeIsolated {
                    guard !didFinish else { return }
                    didFinish = true
                    if exitCode == 0 {
                        onComplete(.success(ACPPromptResult(stopReason: "end_turn", usage: nil)))
                    } else {
                        let msg = stderrLines.isEmpty ? "agy exited with code \(exitCode)" : stderrLines.joined(separator: "\n")
                        onComplete(.failure(ACPError.rpcError(code: Int(exitCode), message: msg)))
                    }
                }
            }
        )

        if !ok {
            onComplete(.failure(ACPError.processStartFailed))
        }
    }

    func cancel() {
        activeProcess?.terminate()
        activeProcess = nil
    }
}

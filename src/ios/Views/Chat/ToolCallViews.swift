//
//  ToolCallViews.swift
//  Antigravity for iOS — OpenMinis-inspired thinking drawer, tool capsule, and tool detail sheet
//

import SwiftUI

struct ThinkingBlockView: View {
    let content: String
    let isStreaming: Bool
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.purple)
                    Text(isStreaming ? "Thinking..." : "Reasoning")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    if isStreaming {
                        ProgressView().controlSize(.mini)
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .buttonStyle(.plain)

            if isExpanded {
                Text(content)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .background(Color.purple.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.purple.opacity(0.16), lineWidth: 0.6)
        )
    }
}

struct ToolCapsuleView: View {
    let block: ChatBlock
    var onTapDetail: () -> Void

    private var iconInfo: (name: String, color: Color) {
        let n = (block.toolName ?? block.toolKind ?? "").lowercased()
        if n.contains("command") || n.contains("execute") || n.contains("shell") {
            return ("terminal.fill", .green)
        } else if n.contains("edit") || n.contains("write") || n.contains("replace") {
            return ("square.and.pencil", .orange)
        } else if n.contains("read") || n.contains("view") {
            return ("doc.text.fill", .cyan)
        } else if n.contains("search") || n.contains("grep") || n.contains("find") {
            return ("magnifyingglass", .blue)
        } else if n.contains("subagent") || n.contains("swarm") {
            return ("person.2.fill", .purple)
        } else if n.contains("web") || n.contains("browser") {
            return ("globe", .indigo)
        }
        return ("wrench.and.screwdriver.fill", .teal)
    }

    private var isRunning: Bool {
        block.toolStatus == "in_progress" || block.toolStatus == "pending"
    }

    var body: some View {
        Button(action: onTapDetail) {
            HStack(spacing: 8) {
                Image(systemName: iconInfo.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(iconInfo.color, in: Circle())

                VStack(alignment: .leading, spacing: 1) {
                    Text(block.toolTitle ?? block.toolName ?? "Tool")
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let output = block.toolOutput, !output.isEmpty {
                        Text(output.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if isRunning {
                    ProgressView().controlSize(.mini)
                } else if block.toolStatus == "failed" {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.green)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(ChatColors.toolBg)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(ChatColors.toolBorder, lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
    }
}

struct ToolDetailSheet: View {
    let block: ChatBlock
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label(block.toolName ?? "Tool", systemImage: "wrench.and.screwdriver")
                            .font(.headline)
                        Spacer()
                        Text((block.toolStatus ?? "done").uppercased())
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                    }

                    if let title = block.toolTitle, !title.isEmpty {
                        sectionBox(title: "Action", content: title)
                    }
                    if let args = block.toolArgs, !args.isEmpty {
                        sectionBox(title: "Arguments", content: args)
                    }
                    if let path = block.diffPath {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Diff: \(path)").font(.caption.bold()).foregroundStyle(.secondary)
                            if let oldT = block.diffOldText, !oldT.isEmpty {
                                Text(oldT)
                                    .font(.system(size: 12, design: .monospaced))
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                            }
                            if let newT = block.diffNewText, !newT.isEmpty {
                                Text(newT)
                                    .font(.system(size: 12, design: .monospaced))
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    if let out = block.toolOutput, !out.isEmpty {
                        sectionBox(title: "Output", content: out)
                    }
                }
                .padding()
            }
            .navigationTitle("Tool Execution")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func sectionBox(title: String, content: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = content
                } label: {
                    Image(systemName: "doc.on.doc").font(.caption)
                }
            }
            ScrollView(.horizontal, showsIndicators: true) {
                Text(content)
                    .font(.system(size: 12.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(ChatColors.codeBg, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

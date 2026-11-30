//
//  MessageViews.swift
//  Antigravity for iOS — OpenMinis-inspired user bubble & modular assistant block feed
//

import SwiftUI

struct ChatMessageRowView: View, Equatable {
    @ScaledMetric(relativeTo: .body) private var bodySize = 15.5

    let message: ChatMessage
    let isActiveMessage: Bool
    let fontScale: Double
    let onTapToolDetail: (ChatBlock) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message
            && lhs.isActiveMessage == rhs.isActiveMessage
            && lhs.fontScale == rhs.fontScale
    }

    var body: some View {
        if message.role == .user {
            userMessageView
        } else {
            assistantMessageView
        }
    }

    private var userMessageView: some View {
        HStack {
            Spacer(minLength: 44)
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(message.attachments) { att in
                            Label(att.fileName, systemImage: att.isImage ? "photo" : "doc")
                                .font(.caption)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(ChatColors.secondaryBg, in: Capsule())
                        }
                    }
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(size: bodySize * fontScale))
                        .foregroundStyle(ChatColors.primaryText)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(ChatColors.userBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            .contextMenu {
                Button {
                    UIPasteboard.general.string = message.text
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
        }
    }

    private var assistantMessageView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(
                        LinearGradient(colors: [.indigo, .blue], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: Circle()
                    )
                Text(message.modelLabel ?? "Antigravity")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if isActiveMessage {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
            }

            if message.blocks.isEmpty && isActiveMessage {
                HStack(spacing: 6) {
                    Text("Working...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            ForEach(message.blocks) { block in
                switch block.kind {
                case .thinking:
                    ThinkingBlockView(
                        content: block.content,
                        isStreaming: isActiveMessage && message.blocks.last?.id == block.id
                    )
                    .equatable()
                case .text:
                    if !block.content.isEmpty {
                        MarkdownView(text: block.content, fontScale: fontScale)
                            .equatable()
                    }
                case .toolCall:
                    ToolCapsuleView(block: block) {
                        onTapToolDetail(block)
                    }
                    .equatable()
                case .info:
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(block.content)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
            }

            if let usage = message.usage, usage.totalTokens > 0 {
                HStack(spacing: 10) {
                    Text("\(usage.inputTokens) in · \(usage.outputTokens) out")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    if usage.thoughtTokens > 0 {
                        Text("\(usage.thoughtTokens) thought")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button {
                        let fullText = message.blocks.filter { $0.kind == .text }.map(\.content).joined(separator: "\n\n")
                        UIPasteboard.general.string = fullText
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

//
//  TokenUsageSheet.swift
//  Antigravity for iOS — Context window & cumulative token usage inspector
//

import SwiftUI

struct TokenUsageSheet: View {
    let session: ChatSession
    let contextWindow: ACPContextWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Context Window") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Used")
                            Spacer()
                            Text("\(formatCount(contextWindow.used)) / \(formatCount(contextWindow.size))")
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: contextWindow.fraction)
                            .tint(contextWindow.fraction > 0.8 ? .orange : .accentColor)
                        Text("\(Int(contextWindow.fraction * 100))% of context window occupied")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section("Session Totals") {
                    LabeledContent("Input Tokens", value: formatCount(session.totalInputTokens))
                    LabeledContent("Output Tokens", value: formatCount(session.totalOutputTokens))
                    LabeledContent("Thinking Tokens", value: formatCount(session.totalThoughtTokens))
                    LabeledContent("Model", value: session.modelId)
                    LabeledContent("Reasoning Effort", value: session.thoughtLevel)
                    LabeledContent("Execution Mode", value: session.modeId)
                }
            }
            .navigationTitle("Token Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func formatCount(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000.0) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000.0) }
        return "\(n)"
    }
}

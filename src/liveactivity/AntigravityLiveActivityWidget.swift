//
//  AntigravityLiveActivityWidget.swift
//  Antigravity for iOS — Dynamic Island & Lock Screen Live Activity presentation
//

import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

@main
struct AntigravityLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        AntigravityLiveActivityWidget()
    }
}

struct AntigravityLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AntigravityActivityAttributes.self) { context in
            lockScreenView(context: context)
                .activityBackgroundTint(Color(UIColor.secondarySystemBackground).opacity(0.92))
                .activitySystemActionForegroundColor(.primary)
                .widgetURL(sessionURL(context.attributes.sessionId))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    phaseBadge(context.state.phase, size: 28)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    trailingIndicator(context: context)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.sessionTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.state.statusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(context.state.phase == "approval" ? .orange : .primary)
                            .lineLimit(1)
                        if !context.state.detailText.isEmpty {
                            Text(context.state.detailText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if context.state.totalSteps > 0 {
                            ProgressView(
                                value: Double(min(context.state.completedSteps, context.state.totalSteps)),
                                total: Double(context.state.totalSteps)
                            )
                            .tint(tintColor(for: context.state.phase))
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                Image(systemName: symbolName(for: context.state.phase))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tintColor(for: context.state.phase))
            } compactTrailing: {
                if context.state.pendingApprovals > 0 {
                    Text("!")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(.orange, in: Circle())
                } else if context.state.totalSteps > 0 {
                    Text("\(context.state.completedSteps)/\(context.state.totalSteps)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                } else if context.state.phase == "running" {
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 44)
                } else {
                    Image(systemName: symbolName(for: context.state.phase))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tintColor(for: context.state.phase))
                }
            } minimal: {
                Image(systemName: symbolName(for: context.state.phase))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tintColor(for: context.state.phase))
            }
            .widgetURL(sessionURL(context.attributes.sessionId))
        }
    }

    @ViewBuilder
    private func lockScreenView(context: ActivityViewContext<AntigravityActivityAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                phaseBadge(context.state.phase, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.sessionTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(context.state.statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(context.state.phase == "approval" ? .orange : .secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                trailingIndicator(context: context)
            }

            if !context.state.detailText.isEmpty {
                Text(context.state.detailText)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if context.state.totalSteps > 0 {
                ProgressView(
                    value: Double(min(context.state.completedSteps, context.state.totalSteps)),
                    total: Double(context.state.totalSteps)
                )
                .tint(tintColor(for: context.state.phase))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func trailingIndicator(context: ActivityViewContext<AntigravityActivityAttributes>) -> some View {
        if context.state.pendingApprovals > 0 {
            Label("\(context.state.pendingApprovals)", systemImage: "hand.raised.fill")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.orange)
        } else if context.state.totalSteps > 0 {
            Text("\(context.state.completedSteps)/\(context.state.totalSteps)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
        } else if context.state.phase == "running" {
            Text(context.attributes.startedAt, style: .timer)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func phaseBadge(_ phase: String, size: CGFloat) -> some View {
        Image(systemName: symbolName(for: phase))
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tintColor(for: phase), in: Circle())
    }

    private func symbolName(for phase: String) -> String {
        switch phase {
        case "approval": return "hand.raised.fill"
        case "done": return "checkmark"
        case "error": return "exclamationmark.triangle.fill"
        default: return "sparkles"
        }
    }

    private func tintColor(for phase: String) -> Color {
        switch phase {
        case "approval": return .orange
        case "done": return .green
        case "error": return .red
        default: return .indigo
        }
    }

    private func sessionURL(_ sessionId: String) -> URL? {
        URL(string: "antigravity://session/\(sessionId)")
    }
}

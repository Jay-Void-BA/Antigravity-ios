//
//  SidebarViews.swift
//  Antigravity for iOS — OpenMinis-inspired session row with category circular tint & status badges
//

import SwiftUI

func sessionCategoryIcon(for category: String) -> (systemName: String, color: Color) {
    switch category {
    case "code":     return ("terminal.fill", .orange)
    case "writing":  return ("doc.text.fill", .blue)
    case "research": return ("globe.americas.fill", .teal)
    case "analysis": return ("chart.pie.fill", .indigo)
    case "design":   return ("paintpalette.fill", .pink)
    case "chat":     return ("bubble.left.fill", .green)
    default:         return ("sparkles", .indigo)
    }
}

struct SessionRowView: View {
    let session: ChatSession
    let isRunning: Bool
    let needsApproval: Bool
    var snippet: String? = nil

    private var iconInfo: (systemName: String, color: Color) {
        sessionCategoryIcon(for: session.category)
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    Circle()
                        .fill(iconInfo.color.opacity(0.18))
                    Image(systemName: iconInfo.systemName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(iconInfo.color)
                }
                .frame(width: 42, height: 42)

                if needsApproval {
                    Text("!")
                        .font(.system(size: 10, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(.orange, in: Circle())
                        .overlay(Circle().stroke(Color(UIColor.systemBackground), lineWidth: 1.5))
                } else if isRunning {
                    ProgressView()
                        .controlSize(.mini)
                        .padding(2)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if session.pinnedAt != nil {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                    Text(session.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(relativeTime(session.updatedAt))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Text(snippet ?? (session.lastMessagePreview.isEmpty ? session.workspacePath : session.lastMessagePreview))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }

    private func relativeTime(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        } else if cal.isDateInYesterday(date) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

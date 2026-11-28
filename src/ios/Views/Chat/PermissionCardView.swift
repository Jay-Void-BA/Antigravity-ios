//
//  PermissionCardView.swift
//  Antigravity for iOS — Interactive ACP permission approval card (Allow / Allow Always / Deny)
//

import SwiftUI

struct PermissionCardView: View {
    let request: ACPPendingPermission
    let onSelect: (ACPPermissionOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Permission Required")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(request.toolCall.name)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            Text(request.toolCall.title)
                .font(.system(size: 13, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ChatColors.codeBg, in: RoundedRectangle(cornerRadius: 8))

            if !request.toolCall.argsSummary.isEmpty {
                Text(request.toolCall.argsSummary)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }

            HStack(spacing: 8) {
                ForEach(request.options) { opt in
                    let isReject = (opt.kind ?? "").contains("reject") || opt.optionId.lowercased().contains("deny")
                    Button {
                        onSelect(opt)
                    } label: {
                        Text(opt.name)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(isReject ? Color.red.opacity(0.14) : Color.accentColor)
                            .foregroundStyle(isReject ? Color.red : Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

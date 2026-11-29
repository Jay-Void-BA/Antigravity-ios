//
//  PermissionCardView.swift
//  Antigravity for iOS — Interactive ACP permission approval card (Allow / Allow Always / Deny)
//

import SwiftUI

struct PermissionCardView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let request: ACPPendingPermission
    var showsFullDetails = false
    let onSelect: (ACPPermissionOption) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Permission Required", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            if !request.toolCall.name.isEmpty {
                Text(request.toolCall.name)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            Text(request.toolCall.title)
                .font(.subheadline.monospaced())
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ChatColors.codeBg, in: RoundedRectangle(cornerRadius: 8))

            if !request.toolCall.argsSummary.isEmpty {
                Text(request.toolCall.argsSummary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(showsFullDetails ? nil : 4)
                    .textSelection(.enabled)
            }

            if dynamicTypeSize.isAccessibilitySize {
                stackedOptions
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        ForEach(request.options) { option in
                            optionButton(option, inline: true)
                        }
                    }
                    stackedOptions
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

    private var stackedOptions: some View {
        VStack(spacing: 8) {
            ForEach(request.options) { option in
                optionButton(option, inline: false)
            }
        }
    }

    private func optionButton(_ option: ACPPermissionOption, inline: Bool) -> some View {
        let isReject = option.kind?.contains("reject") == true || option.optionId.lowercased().contains("deny")
        return Button {
            onSelect(option)
        } label: {
            Text(option.name)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: inline, vertical: true)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(isReject ? .red : .accentColor)
    }
}

struct PermissionReviewSheet: View {
    @ObservedObject var vm: ChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(vm.pendingPermissions) { request in
                        PermissionCardView(request: request, showsFullDetails: true) {
                            vm.respondPermission(request, option: $0)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Review Permissions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .onChange(of: vm.pendingPermissions.isEmpty) { empty in
            if empty { dismiss() }
        }
    }
}

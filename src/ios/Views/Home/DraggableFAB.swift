//
//  DraggableFAB.swift
//  Antigravity for iOS — OpenMinis-inspired draggable Floating Action Buttons (New Chat + Terminal)
//

import SwiftUI

struct DraggableFABCluster: View {
    @Binding var onLeft: Bool
    let onNewChat: () -> Void
    let onOpenTerminal: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragX: CGFloat = 0

    var body: some View {
        HStack {
            if !onLeft { Spacer() }

            VStack(spacing: 12) {
                Button(action: onOpenTerminal) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 46, height: 46)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 0.7))
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Terminal")

                Button(action: onNewChat) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(
                            LinearGradient(colors: [AppSettings.shared.accentChoice.color, .blue],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: Circle()
                        )
                        .shadow(color: AppSettings.shared.accentChoice.color.opacity(0.35), radius: 10, y: 5)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("New Chat")
            }
            .offset(x: dragX)
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { val in
                        dragX = val.translation.width * 0.45
                    }
                    .onEnded { val in
                        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.75)) {
                            if !onLeft && val.translation.width < -90 { onLeft = true }
                            else if onLeft && val.translation.width > 90 { onLeft = false }
                            dragX = 0
                        }
                    }
            )
            .padding(.horizontal, 18)
            .padding(.bottom, 18)

            if onLeft { Spacer() }
        }
    }
}

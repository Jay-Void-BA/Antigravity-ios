//
//  AppearanceSettingsView.swift
//  Antigravity for iOS — Theme, accent color, font scale, live i18n language picker, FAB side, background & alerts
//

import SwiftUI
import UIKit

struct AppearanceSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        List {
            Section("Theme") {
                Picker("Appearance", selection: $settings.appearanceMode) {
                    Text("System").tag(0)
                    Text("Light").tag(1)
                    Text("Dark").tag(2)
                }
                .pickerStyle(.segmented)

                Picker("Language", selection: Binding(
                    get: { settings.selectedLanguage },
                    set: { settings.selectedLanguage = $0 }
                )) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.nativeTitle).tag(lang)
                    }
                }
            }

            Section("Accent Color") {
                HStack(spacing: 14) {
                    ForEach(AppAccentChoice.allCases) { choice in
                        Button {
                            settings.accentChoice = choice
                        } label: {
                            Circle()
                                .fill(choice.color)
                                .frame(width: 28, height: 28)
                                .overlay {
                                    if settings.accentChoice == choice {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(choice == .monochrome ? Color(UIColor.systemBackground) : .white)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.title)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Typography & Layout") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Chat Font Scale")
                        Spacer()
                        Text("\(Int(settings.fontScale * 100))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.fontScale, in: 0.85...1.35, step: 0.05)
                }
                Toggle("Place Floating Buttons on Left", isOn: $settings.fabOnLeft)
            }

            Section("Background & Notifications") {
                Toggle("Background CPU Governor", isOn: $settings.backgroundGovernorEnabled)
                Toggle("Notify on Turn Completion", isOn: $settings.notifyOnCompletion)
                Toggle("Notify on Permission Approval", isOn: $settings.notifyOnPermission)
            }
        }
        .navigationTitle(AppLocalized("Appearance"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

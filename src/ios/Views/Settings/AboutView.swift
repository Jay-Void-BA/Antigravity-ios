//
//  AboutView.swift
//  Antigravity for iOS — Project info, author (Jay-Void-BA), and GPL-3.0 credits
//

import SwiftUI

struct AboutView: View {
    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 38, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 72, height: 72)
                        .background(
                            LinearGradient(colors: [.indigo, .blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                    Text("Antigravity for iOS")
                        .font(.title3.weight(.bold))
                    Text("Version \(appVersion)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text("Local on-device Google Antigravity running inside Alpine Linux aarch64 via iSH-ARM64.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section("Author & Source") {
                LabeledContent("Maintainer", value: "Jay-Void-BA")
                LabeledContent("License", value: "GNU GPL v3.0")
                Link(destination: URL(string: "https://github.com/Jay-Void-BA/Antigravity-ios")!) {
                    Label("GitHub Repository", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }

            Section("Open-Source Acknowledgements") {
                Link(destination: URL(string: "https://github.com/OpenMinis/ish-arm64")!) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("OpenMinis / ish-arm64").font(.subheadline.weight(.medium))
                        Text("ARM64 Linux userspace emulator backend (GPL-3.0)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Link(destination: URL(string: "https://github.com/OpenMinis/OpenMinis")!) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("OpenMinis").font(.subheadline.weight(.medium))
                        Text("Reference UI design and iOS iSH/Terminal foundation (GPL-3.0)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Link(destination: URL(string: "https://antigravity.google")!) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Google Antigravity CLI").font(.subheadline.weight(.medium))
                        Text("Official linux_arm64_musl Antigravity agent runtime").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(AppLocalized("About Antigravity iOS"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

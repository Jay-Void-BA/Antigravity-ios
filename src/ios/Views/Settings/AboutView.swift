//
//  AboutView.swift
//  Antigravity for iOS — Project info, author (Jay-Void-BA), and GPL-3.0 §5(d) Legal Notices
//

import SwiftUI

private struct BundledTextDocument: Identifiable {
    let id = UUID()
    let title: String
    let body: String
}

struct AboutView: View {
    @State private var activeDocument: BundledTextDocument?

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
                    Text(AppLocalized("Version %@", appVersion))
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

            Section {
                Button {
                    openBundledFile(resource: "LICENSE", ext: nil, title: AppLocalized("GNU GPL v3.0 License"))
                } label: {
                    Label("GNU GPL v3.0 License", systemImage: "doc.text")
                }
                Button {
                    openBundledFile(resource: "THIRD_PARTY_LICENSES", ext: "md", title: AppLocalized("Third-Party Licenses"))
                } label: {
                    Label("Third-Party Licenses", systemImage: "list.bullet.rectangle")
                }
                Button {
                    openBundledFile(resource: "LICENSE", ext: "IOS", title: "LICENSE.IOS (iSH)")
                } label: {
                    Label("iSH App Store Notice (LICENSE.IOS)", systemImage: "info.circle")
                }
                if Bundle.main.url(forResource: "alpine-packages", withExtension: "txt") != nil {
                    Button {
                        openBundledFile(resource: "alpine-packages", ext: "txt", title: AppLocalized("Bundled Alpine Packages"))
                    } label: {
                        Label("Bundled Alpine Packages", systemImage: "shippingbox")
                    }
                }
            } header: {
                Text("Legal Notices")
            } footer: {
                Text("Copyright © 2026 Jay-Void-BA. This program comes with ABSOLUTELY NO WARRANTY; you may redistribute and/or modify it under the terms of the GNU General Public License v3.0. Independent open-source project not affiliated with Google LLC.")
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
                Link(destination: URL(string: "https://alpinelinux.org")!) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Alpine Linux \(RootfsManager.shared.alpineRelease) (aarch64)").font(.subheadline.weight(.medium))
                        Text("Lightweight musl Linux guest rootfs (MIT / GPL / BSD)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Link(destination: URL(string: "https://antigravity.google/terms")!) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Google Antigravity CLI").font(.subheadline.weight(.medium))
                        Text("Fetched on-device directly from Google under Antigravity Terms of Service").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(AppLocalized("About Antigravity iOS"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $activeDocument) { doc in
            NavigationStack {
                ScrollView {
                    Text(doc.body)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle(doc.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { activeDocument = nil }
                    }
                }
            }
        }
    }

    private func openBundledFile(resource: String, ext: String?, title: String) {
        if let url = Bundle.main.url(forResource: resource, withExtension: ext),
           let content = try? String(contentsOf: url, encoding: .utf8) {
            activeDocument = BundledTextDocument(title: title, body: content)
        } else {
            activeDocument = BundledTextDocument(
                title: title,
                body: AppLocalized("See the repository at https://github.com/Jay-Void-BA/Antigravity-ios for the full license document.")
            )
        }
    }
}

//
//  MirrorSpeedTestView.swift
//  Antigravity for iOS — Alpine APK / pip / npm mirror latency test & switcher (adapted from OpenMinis, GPL-3.0)
//

import SwiftUI

enum MirrorCategory: String, CaseIterable, Identifiable {
    case alpine, pip, npm
    var id: String { rawValue }
    var title: String {
        switch self {
        case .alpine: return "Alpine APK"
        case .pip: return "Python pip"
        case .npm: return "Node.js npm"
        }
    }
}

struct MirrorOption: Identifiable, Hashable {
    let id: String
    let name: String
    let baseURL: String
    let testURL: String
    let category: MirrorCategory
    let region: String
}

struct MirrorSpeedTestView: View {
    @State private var selectedCategory: MirrorCategory = .alpine
    @State private var latencies: [String: Int] = [:]
    @State private var failedIds: Set<String> = []
    @State private var isTesting = false
    @State private var activeMirrorURL: String = ""
    @State private var statusBanner: String?

    private static let mirrors: [MirrorOption] = [
        // Alpine APK
        .init(id: "apk.official", name: "Official CDN", baseURL: "https://dl-cdn.alpinelinux.org/alpine/", testURL: "https://dl-cdn.alpinelinux.org/alpine/v3.21/main/aarch64/APKINDEX.tar.gz", category: .alpine, region: "Global"),
        .init(id: "apk.tuna", name: "Tsinghua TUNA", baseURL: "https://mirrors.tuna.tsinghua.edu.cn/alpine/", testURL: "https://mirrors.tuna.tsinghua.edu.cn/alpine/v3.21/main/aarch64/APKINDEX.tar.gz", category: .alpine, region: "China"),
        .init(id: "apk.aliyun", name: "Alibaba Cloud", baseURL: "https://mirrors.aliyun.com/alpine/", testURL: "https://mirrors.aliyun.com/alpine/v3.21/main/aarch64/APKINDEX.tar.gz", category: .alpine, region: "China"),
        .init(id: "apk.ustc", name: "USTC", baseURL: "https://mirrors.ustc.edu.cn/alpine/", testURL: "https://mirrors.ustc.edu.cn/alpine/v3.21/main/aarch64/APKINDEX.tar.gz", category: .alpine, region: "China"),
        .init(id: "apk.jaist", name: "JAIST Japan", baseURL: "https://ftp.jaist.ac.jp/pub/Linux/alpine/", testURL: "https://ftp.jaist.ac.jp/pub/Linux/alpine/v3.21/main/aarch64/APKINDEX.tar.gz", category: .alpine, region: "Asia"),
        // Python pip
        .init(id: "pip.official", name: "Official PyPI", baseURL: "https://pypi.org/simple/", testURL: "https://pypi.org/simple/", category: .pip, region: "Global"),
        .init(id: "pip.tuna", name: "Tsinghua TUNA", baseURL: "https://pypi.tuna.tsinghua.edu.cn/simple/", testURL: "https://pypi.tuna.tsinghua.edu.cn/simple/", category: .pip, region: "China"),
        .init(id: "pip.aliyun", name: "Alibaba Cloud", baseURL: "https://mirrors.aliyun.com/pypi/simple/", testURL: "https://mirrors.aliyun.com/pypi/simple/", category: .pip, region: "China"),
        .init(id: "pip.ustc", name: "USTC", baseURL: "https://mirrors.ustc.edu.cn/pypi/web/simple/", testURL: "https://mirrors.ustc.edu.cn/pypi/web/simple/", category: .pip, region: "China"),
        // Node npm
        .init(id: "npm.official", name: "Official npm", baseURL: "https://registry.npmjs.org/", testURL: "https://registry.npmjs.org/", category: .npm, region: "Global"),
        .init(id: "npm.mirror", name: "npmmirror", baseURL: "https://registry.npmmirror.com/", testURL: "https://registry.npmmirror.com/", category: .npm, region: "China"),
    ]

    private var currentMirrors: [MirrorOption] {
        Self.mirrors.filter { $0.category == selectedCategory }
    }

    var body: some View {
        List {
            Section {
                Picker("Package Manager", selection: $selectedCategory) {
                    ForEach(MirrorCategory.allCases) { cat in
                        Text(cat.title).tag(cat)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: selectedCategory) { _ in readCurrentConfig() }
            }

            if let banner = statusBanner {
                Section {
                    Text(banner).font(.caption).foregroundStyle(.green)
                }
            }

            Section("Mirrors") {
                ForEach(currentMirrors) { m in
                    Button {
                        applyMirror(m)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(m.name).foregroundStyle(.primary).font(.subheadline.weight(.medium))
                                    Text(m.region)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.secondary)
                                }
                                Text(m.baseURL)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let ms = latencies[m.id] {
                                Text("\(ms) ms")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(ms < 200 ? .green : (ms < 600 ? .orange : .red))
                            } else if failedIds.contains(m.id) {
                                Text("Timeout").font(.caption).foregroundStyle(.red)
                            }
                            if activeMirrorURL.contains(m.baseURL) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Package Mirrors")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await runSpeedTest() }
                } label: {
                    if isTesting { ProgressView().controlSize(.small) }
                    else { Text("Test All") }
                }
                .disabled(isTesting)
            }
        }
        .onAppear { readCurrentConfig() }
    }

    private func readCurrentConfig() {
        let path: String
        switch selectedCategory {
        case .alpine: path = "/etc/apk/repositories"
        case .pip: path = "/etc/pip/pip.conf"
        case .npm: path = "/root/.npmrc"
        }
        activeMirrorURL = (try? String(contentsOf: RootfsManager.shared.hostURL(forLinuxPath: path), encoding: .utf8)) ?? ""
    }

    private func applyMirror(_ mirror: MirrorOption) {
        let linuxPath: String
        let content: String
        switch mirror.category {
        case .alpine:
            linuxPath = "/etc/apk/repositories"
            content = "\(mirror.baseURL)v3.21/main\n\(mirror.baseURL)v3.21/community\n"
        case .pip:
            linuxPath = "/etc/pip/pip.conf"
            let host = URL(string: mirror.baseURL)?.host ?? ""
            content = "[global]\nindex-url = \(mirror.baseURL)\ntrusted-host = \(host)\nbreak-system-packages = true\n"
        case .npm:
            linuxPath = "/root/.npmrc"
            content = "registry=\(mirror.baseURL)\n"
        }

        let dst = RootfsManager.shared.hostURL(forLinuxPath: linuxPath)
        try? FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? content.write(to: dst, atomically: true, encoding: .utf8)
        RootfsManager.shared.ensureParentDirsInMetaDB(for: linuxPath)
        RootfsManager.shared.ensureFakefsMetadata(for: linuxPath, isDirectory: false)
        activeMirrorURL = content
        statusBanner = "Switched \(mirror.category.title) to \(mirror.name)"
    }

    private func runSpeedTest() async {
        isTesting = true
        defer { isTesting = false }
        let targets = currentMirrors
        await withTaskGroup(of: (String, Int?).self) { group in
            for m in targets {
                group.addTask {
                    guard let url = URL(string: m.testURL) else { return (m.id, nil) }
                    var req = URLRequest(url: url)
                    req.httpMethod = "HEAD"
                    req.timeoutInterval = 5
                    let t0 = CFAbsoluteTimeGetCurrent()
                    do {
                        let (_, resp) = try await URLSession.shared.data(for: req)
                        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        guard (200...399).contains(code) else { return (m.id, nil) }
                        let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
                        return (m.id, ms)
                    } catch {
                        return (m.id, nil)
                    }
                }
            }
            for await (id, ms) in group {
                if let ms { latencies[id] = ms; failedIds.remove(id) }
                else { failedIds.insert(id) }
            }
        }
    }
}

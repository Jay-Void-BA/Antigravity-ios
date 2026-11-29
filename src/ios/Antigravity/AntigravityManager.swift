//
//  AntigravityManager.swift
//  Antigravity for iOS — Boots Alpine Linux iSH-ARM64, manages `agy` CLI installation/updates,
//  Google OAuth / Gemini API key authentication, settings.json, MCP servers, Skills/Rules, and mounts.
//

import Foundation
import CryptoKit
import SwiftUI

enum AuthMode: String, CaseIterable, Identifiable {
    case googleOAuth = "oauth"
    case geminiAPIKey = "gemini"
    var id: String { rawValue }
}

struct MCPServerConfig: Identifiable, Codable, Equatable {
    var id: String { name }
    var name: String
    var transport: String // "stdio" | "http" | "sse"
    var command: String
    var args: [String]
    var url: String
    var env: [String: String]
    var enabled: Bool
}

struct SkillItem: Identifiable, Equatable {
    let id: String
    let name: String
    let description: String
    let path: URL
    let isRule: Bool
    let scope: String // "Global" | "Workspace"
}

struct MountedFolderEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var linuxPath: String
    var bookmarkData: Data
    var readOnly: Bool
}

@MainActor
final class AntigravityManager: ObservableObject {
    static let shared = AntigravityManager()
    private let logger = AppLogger(category: "AntigravityManager")

    static let manifestURL = URL(string: "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64_musl.json")!

    @Published private(set) var isBooting = false
    @Published private(set) var isReady = false
    @Published private(set) var bootProgress: Double = 0
    @Published private(set) var bootMessage: String = AppLocalized("Preparing Alpine Linux...")
    @Published private(set) var bootError: String?

    @Published private(set) var installedAgyVersion: String = AppLocalized("Not installed")
    @Published private(set) var latestAgyManifest: AgyReleaseManifest?
    @Published private(set) var isUpdatingAgy = false
    @Published private(set) var updateProgress: Double = 0
    @Published private(set) var updateProgressText: String = ""
    @Published private(set) var downloadDownloadedBytes: Int64 = 0
    @Published private(set) var downloadTotalBytes: Int64 = 0
    @Published private(set) var downloadBytesPerSecond: Double = 0
    @Published private(set) var downloadActiveThreads: Int = 0
    @Published private(set) var updateErrorMessage: String?

    @Published private(set) var isAuthenticated = false
    @Published private(set) var authStatusLabel: String = AppLocalized("Not signed in")
    @Published var authMode: AuthMode = .googleOAuth
    @Published var isLoginInProgress = false
    @Published var loginPromptMessage: String?

    @Published var mountedFolders: [MountedFolderEntry] = []

    private var bootTask: Task<Void, Error>?
    private var loginProcess: ISHInteractiveProcess?
    private var updateTask: Task<Void, Never>?
    private var activeSecurityURLs: [UUID: URL] = [:]
    private let mountsStorageKey = "antigravity.mountedFolders.v1"

    private init() {
        loadMountedFolders()
    }

    var agyBinaryHostURL: URL {
        RootfsManager.shared.hostURL(forLinuxPath: "/usr/local/bin/agy")
    }

    var isAgyBinaryPresent: Bool {
        FileManager.default.fileExists(atPath: agyBinaryHostURL.path)
    }

    var settingsJSONHostURL: URL {
        RootfsManager.shared.hostURL(forLinuxPath: "/root/.gemini/antigravity-cli/settings.json")
    }

    var oauthTokenHostURL: URL {
        RootfsManager.shared.hostURL(forLinuxPath: "/root/.gemini/antigravity-cli/antigravity-oauth-token")
    }

    // MARK: - Boot Pipeline

    func ensureEnvironmentReady() async throws {
        try Task.checkCancellation()
        if isReady && ISHKernel.shared.isBooted { return }

        // The app, ACP, headless chat, and sign-in all wait for the same boot result.
        let startup: Task<Void, Error>
        if let bootTask {
            startup = bootTask
        } else {
            startup = Task {
                defer { self.bootTask = nil }
                try await self.bootEnvironment()
            }
            bootTask = startup
        }
        try await startup.value
        try Task.checkCancellation()
    }

    private func bootEnvironment() async throws {
        isBooting = true
        if isReady { isReady = false }
        bootError = nil
        bootProgress = 0.05
        bootMessage = AppLocalized("Checking Alpine Linux rootfs...")
        defer { isBooting = false }

        do {
            try await Task.detached(priority: .userInitiated) {
                try RootfsManager.shared.installIfNeeded { frac, status in
                    Task { @MainActor in
                        let manager = AntigravityManager.shared
                        guard manager.isBooting, manager.bootProgress < 0.78 else { return }
                        manager.bootProgress = 0.05 + frac * 0.70
                        manager.bootMessage = status
                    }
                }
            }.value

            bootProgress = 0.78
            bootMessage = AppLocalized("Booting iSH-ARM64 kernel...")

            ISHKernel.shared.customResolvConfProvider = {
                ContainerDnsSettings.customResolvConf()
            }
            EnvVarStore.shared.syncToKernel()

            if !ISHKernel.shared.isBooted {
                let rootPath = RootfsManager.shared.rootfsPath.path
                let err = await Task.detached(priority: .userInitiated) {
                    ISHKernel.shared.boot(withRootPath: rootPath)
                }.value
                guard err >= 0 else {
                    throw NSError(domain: "ISHKernel", code: Int(err), userInfo: [
                        NSLocalizedDescriptionKey: AppLocalized("iSH-ARM64 kernel boot failed (%d)", err)
                    ])
                }
            }

            bootProgress = 0.88
            bootMessage = AppLocalized("Applying system overlays & mounts...")
            RootfsManager.shared.applyDefaultMountOverlay()
            NetworkMonitor.shared.start()
            OpenURLBroker.shared.startWatchingGuestBridgeFile()
            reapplyMountedFolders()

            bootProgress = 0.95
            bootMessage = AppLocalized("Checking Antigravity CLI...")
            refreshLocalStatus()

            bootProgress = 1.0
            bootMessage = AppLocalized("Ready")
            isReady = true
            logger.info("Environment ready. agy=\(installedAgyVersion) auth=\(authStatusLabel)")
        } catch {
            bootError = error.localizedDescription
            logger.error("Boot failed: \(error.localizedDescription)")
            throw error
        }
    }

    func refreshLocalStatus() {
        let verFile = RootfsManager.shared.hostURL(forLinuxPath: "/etc/antigravity-version")
        if let v = try? String(contentsOf: verFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            installedAgyVersion = v
        } else if isAgyBinaryPresent {
            installedAgyVersion = AppLocalized("Installed")
        } else {
            installedAgyVersion = AppLocalized("Not installed")
        }

        // Check settings.json for Gemini API key mode vs Google OAuth token
        let settings = readSettingsJSON()
        let provider = settings["modelProvider"] as? String
        let hasApiKey = !(EnvVarStore.shared.value(forKey: "GEMINI_API_KEY") ?? "").isEmpty
        let hasOAuth = FileManager.default.fileExists(atPath: oauthTokenHostURL.path)

        if provider == "gemini" && hasApiKey {
            authMode = .geminiAPIKey
            isAuthenticated = true
            authStatusLabel = AppLocalized("Gemini API Key")
        } else if hasOAuth {
            authMode = .googleOAuth
            isAuthenticated = true
            authStatusLabel = AppLocalized("Google Account (OAuth)")
        } else if hasApiKey {
            authMode = .geminiAPIKey
            isAuthenticated = false
            authStatusLabel = AppLocalized("API Key set (enable Gemini provider)")
        } else {
            isAuthenticated = false
            authStatusLabel = AppLocalized("Not signed in")
        }
    }

    func buildExecutionEnvironment() -> [String: String] {
        var env = EnvVarStore.shared.allAsDict()
        env["HOME"] = "/root"
        env["SSL_CERT_FILE"] = "/etc/ssl/certs/ca-certificates.crt"
        env["GODEBUG"] = "asyncpreemptoff=1"
        env["GOMAXPROCS"] = "2"
        env["BROWSER"] = "/usr/local/bin/agy-open"
        return env
    }

    // MARK: - Antigravity CLI Manifest Check & On-Device Update

    func checkLatestAgyVersion() async throws -> AgyReleaseManifest {
        let (data, response) = try await URLSession.shared.data(from: Self.manifestURL)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.url?.scheme == "https" else {
            throw URLError(.badServerResponse)
        }
        let manifest = try JSONDecoder().decode(AgyReleaseManifest.self, from: data)
        guard manifest.validatedDownloadURL != nil else {
            throw URLError(.cannotParseResponse)
        }
        latestAgyManifest = manifest
        return manifest
    }

    var formattedDownloadMetrics: String {
        guard downloadTotalBytes > 0 || downloadDownloadedBytes > 0 else { return "" }
        let dl = ByteCountFormatter.string(fromByteCount: downloadDownloadedBytes, countStyle: .file)
        let tot = downloadTotalBytes > 0
            ? ByteCountFormatter.string(fromByteCount: downloadTotalBytes, countStyle: .file)
            : "?"
        var parts = ["\(dl) / \(tot)"]
        if downloadBytesPerSecond > 1024 {
            let spd = ByteCountFormatter.string(fromByteCount: Int64(downloadBytesPerSecond), countStyle: .file)
            parts.append("\(spd)/s")
        }
        if downloadActiveThreads > 1 {
            parts.append(AppLocalized("%d threads", Int32(downloadActiveThreads)))
        }
        return parts.joined(separator: " · ")
    }

    func startInstallOrUpdateAgy() {
        guard !isUpdatingAgy else { return }
        updateErrorMessage = nil
        updateTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.installOrUpdateAgy()
            } catch is CancellationError {
                self.updateProgressText = AppLocalized("Download cancelled")
            } catch SegmentedDownloadError.cancelled {
                self.updateProgressText = AppLocalized("Download cancelled")
            } catch {
                self.updateErrorMessage = AppLocalized("Update failed: %@", error.localizedDescription)
            }
            self.updateTask = nil
        }
    }

    func cancelAgyUpdate() {
        updateTask?.cancel()
        updateTask = nil
    }

    func installOrUpdateAgy() async throws {
        guard !isUpdatingAgy else { return }
        isUpdatingAgy = true
        updateErrorMessage = nil
        updateProgress = 0.01
        downloadDownloadedBytes = 0
        downloadTotalBytes = 0
        downloadBytesPerSecond = 0
        downloadActiveThreads = 0
        updateProgressText = AppLocalized("Fetching latest Antigravity CLI manifest...")
        defer {
            isUpdatingAgy = false
            downloadBytesPerSecond = 0
            downloadActiveThreads = 0
        }

        let manifest = try await checkLatestAgyVersion()
        guard let downloadURL = manifest.validatedDownloadURL else {
            throw NSError(domain: "AntigravityManager", code: 1, userInfo: [NSLocalizedDescriptionKey: AppLocalized("Invalid manifest URL")])
        }

        updateProgress = 0.02
        updateProgressText = AppLocalized("Downloading Antigravity CLI v%@...", manifest.version)

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-\(manifest.version)-\(UUID().uuidString).tar.gz")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        try await SegmentedDownloader.download(
            from: downloadURL,
            to: tempFile,
            threads: SegmentedDownloader.defaultThreadCount
        ) { snap in
            Task { @MainActor [weak self] in
                guard let self, self.isUpdatingAgy, self.updateProgress < 0.85 else { return }
                self.downloadDownloadedBytes = snap.downloadedBytes
                self.downloadTotalBytes = snap.totalBytes
                self.downloadBytesPerSecond = snap.bytesPerSecond
                self.downloadActiveThreads = snap.activeThreads
                self.updateProgress = max(self.updateProgress, 0.02 + snap.fraction * 0.82)
            }
        }

        try Task.checkCancellation()

        downloadActiveThreads = 0
        downloadBytesPerSecond = 0
        updateProgress = 0.86
        updateProgressText = AppLocalized("Verifying SHA-512 checksum...")
        let actualHash = try await Task.detached(priority: .userInitiated) {
            try Self.computeSHA512(fileURL: tempFile)
        }.value

        guard actualHash.lowercased() == manifest.sha512.lowercased() else {
            throw NSError(domain: "AntigravityManager", code: 2, userInfo: [
                NSLocalizedDescriptionKey: AppLocalized("SHA-512 checksum mismatch")
            ])
        }

        try Task.checkCancellation()

        updateProgress = 0.92
        updateProgressText = AppLocalized("Installing into Alpine Linux...")
        let guestTarPath = "/tmp/agy-update-\(UUID().uuidString).tar.gz"
        let rootfs = RootfsManager.shared
        let guestTarHostURL = rootfs.hostURL(forLinuxPath: guestTarPath)
        let fm = FileManager.default
        defer { rootfs.removeFakefsPath(guestTarPath) }
        try fm.copyItem(at: tempFile, to: guestTarHostURL)
        rootfs.ensureParentDirsInMetaDB(for: guestTarPath)
        rootfs.ensureFakefsMetadata(for: guestTarPath, isDirectory: false, mode: 0o100600)

        let installScript = """
        set -e
        extract="$(mktemp -d /tmp/agy-extract.XXXXXX)"
        trap 'rm -rf "$extract"' EXIT
        mkdir -p /usr/local/bin /root/.local/bin
        tar -xzf '\(guestTarPath)' -C "$extract"
        candidate="$extract/antigravity"
        if [ ! -f "$candidate" ]; then candidate="$extract/agy"; fi
        if [ ! -f "$candidate" ] || [ -L "$candidate" ]; then
            echo "Binary not found in archive" >&2
            exit 1
        fi
        chmod 0755 "$candidate"
        "$candidate" --version
        mv -f "$candidate" /usr/local/bin/agy
        ln -sf /usr/local/bin/agy /usr/local/bin/antigravity
        ln -sf /usr/local/bin/agy /root/.local/bin/agy
        printf '%s\\n' '\(manifest.version)' > /etc/antigravity-version
        """

        let result = await runShellCommand(installScript, timeout: 180)
        guard result.exitCode == 0 else {
            throw NSError(domain: "AntigravityManager", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Install failed: \(result.errorOutput.isEmpty ? result.output : result.errorOutput)"
            ])
        }

        updateProgress = 1.0
        installedAgyVersion = manifest.version
        updateProgressText = AppLocalized("Installed Antigravity CLI v%@", manifest.version)
        AntigravityACPClient.shared.stop()
        refreshLocalStatus()
    }

    private static nonisolated func computeSHA512(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA512()
        while true {
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Authentication Helpers

    func startGoogleOAuthLogin(manualCodeFlow: Bool = false) async {
        do {
            try await ensureEnvironmentReady()
        } catch {
            loginPromptMessage = error.localizedDescription
            return
        }

        cancelOAuthLogin()
        isLoginInProgress = true
        loginPromptMessage = manualCodeFlow
            ? "Launching SSH-mode OAuth login... Copy the code from Safari and paste below."
            : "Opening Google Sign-In... Complete authentication in Safari."

        // Ensure modelProvider isn't forced to gemini
        var settings = readSettingsJSON()
        settings.removeValue(forKey: "modelProvider")
        writeSettingsJSON(settings)

        var env = buildExecutionEnvironment()
        if manualCodeFlow {
            env["SSH_CONNECTION"] = "127.0.0.1 1 127.0.0.1 22"
        }

        let proc = ISHInteractiveProcess()
        loginProcess = proc
        let ok = proc.start(
            withExecutable: "/usr/local/bin/agy",
            arguments: ["acp", "--login"],
            workingDirectory: "/root/workspace",
            environment: env,
            lineCallback: { [weak self] line, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        self.loginPromptMessage = trimmed
                    }
                    for tok in trimmed.components(separatedBy: .whitespacesAndNewlines) where tok.hasPrefix("https://") {
                        if let url = URL(string: tok) {
                            OpenURLBroker.shared.offer(url)
                        }
                    }
                }
            },
            exitCallback: { [weak self] code in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isLoginInProgress = false
                    self.loginProcess = nil
                    self.refreshLocalStatus()
                    if code == 0 {
                        self.loginPromptMessage = "Signed in successfully!"
                        AntigravityACPClient.shared.stop()
                    } else {
                        self.loginPromptMessage = "Sign-in exited (code \(code)). You can also run `agy acp --login` directly in the Terminal."
                    }
                }
            }
        )
        if !ok {
            isLoginInProgress = false
            loginPromptMessage = "Failed to launch `agy acp --login`."
        }
    }

    func submitOAuthAuthorizationCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = loginProcess?.writeLine(trimmed)
    }

    func cancelOAuthLogin() {
        loginProcess?.terminate()
        loginProcess = nil
        isLoginInProgress = false
    }

    func configureGeminiAPIKey(_ apiKey: String, customBaseURL: String? = nil) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }

        EnvVarStore.shared.setValue(trimmedKey, forKey: "GEMINI_API_KEY", isSecret: true)
        if let base = customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
            EnvVarStore.shared.setValue(base, forKey: "GOOGLE_GEMINI_BASE_URL", isSecret: false)
        } else {
            EnvVarStore.shared.remove(key: "GOOGLE_GEMINI_BASE_URL")
        }

        var settings = readSettingsJSON()
        settings["modelProvider"] = "gemini"
        writeSettingsJSON(settings)
        AntigravityACPClient.shared.stop()
        refreshLocalStatus()
    }

    func importOAuthTokenFile(from url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let dst = oauthTokenHostURL
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: dst, options: .atomic)
        RootfsManager.shared.ensureParentDirsInMetaDB(for: "/root/.gemini/antigravity-cli/antigravity-oauth-token")
        RootfsManager.shared.ensureFakefsMetadata(for: "/root/.gemini/antigravity-cli/antigravity-oauth-token", isDirectory: false, mode: 0o100600)

        var settings = readSettingsJSON()
        settings.removeValue(forKey: "modelProvider")
        writeSettingsJSON(settings)
        AntigravityACPClient.shared.stop()
        refreshLocalStatus()
    }

    func signOut() async {
        try? await AntigravityACPClient.shared.logout()
        try? FileManager.default.removeItem(at: oauthTokenHostURL)
        RootfsManager.shared.removeFakefsPath("/root/.gemini/antigravity-cli/antigravity-oauth-token")
        var settings = readSettingsJSON()
        settings.removeValue(forKey: "modelProvider")
        writeSettingsJSON(settings)
        EnvVarStore.shared.remove(key: "GEMINI_API_KEY")
        AntigravityACPClient.shared.stop()
        refreshLocalStatus()
    }

    // MARK: - settings.json & MCP & Permissions

    func readSettingsJSON() -> [String: Any] {
        guard let data = try? Data(contentsOf: settingsJSONHostURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    func writeSettingsJSON(_ dict: [String: Any]) {
        do {
            try FileManager.default.createDirectory(at: settingsJSONHostURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: settingsJSONHostURL, options: .atomic)
            RootfsManager.shared.ensureParentDirsInMetaDB(for: "/root/.gemini/antigravity-cli/settings.json")
            RootfsManager.shared.ensureFakefsMetadata(for: "/root/.gemini/antigravity-cli/settings.json", isDirectory: false, mode: 0o100600)
        } catch {
            logger.error("Failed to write settings.json: \(error.localizedDescription)")
        }
    }

    func loadMCPServers() -> [MCPServerConfig] {
        let settings = readSettingsJSON()
        guard let map = settings["mcpServers"] as? [String: [String: Any]] else { return [] }
        return map.keys.sorted().map { name in
            let cfg = map[name] ?? [:]
            let url = cfg["url"] as? String ?? cfg["serverUrl"] as? String ?? ""
            let cmd = cfg["command"] as? String ?? ""
            let args = cfg["args"] as? [String] ?? []
            let env = cfg["env"] as? [String: String] ?? [:]
            let disabled = cfg["disabled"] as? Bool ?? false
            let transport = !url.isEmpty ? (cfg["type"] as? String ?? "http") : "stdio"
            return MCPServerConfig(name: name, transport: transport, command: cmd, args: args, url: url, env: env, enabled: !disabled)
        }
    }

    func saveMCPServers(_ servers: [MCPServerConfig]) {
        var settings = readSettingsJSON()
        var map: [String: [String: Any]] = [:]
        for srv in servers {
            var entry: [String: Any] = [:]
            if srv.transport == "stdio" {
                entry["command"] = srv.command
                if !srv.args.isEmpty { entry["args"] = srv.args }
                if !srv.env.isEmpty { entry["env"] = srv.env }
            } else {
                entry["url"] = srv.url
                entry["type"] = srv.transport
            }
            if !srv.enabled { entry["disabled"] = true }
            map[srv.name] = entry
        }
        settings["mcpServers"] = map
        writeSettingsJSON(settings)
    }

    // MARK: - Skills & Rules

    func loadSkillsAndRules(workspacePath: String) -> [SkillItem] {
        var items: [SkillItem] = []
        let scanDirs: [(String, Bool, String)] = [
            ("/root/.gemini/antigravity-cli/skills", false, "Global"),
            ("/root/.gemini/antigravity-cli/rules", true, "Global"),
            ("\(workspacePath)/.agents/skills", false, "Workspace"),
            ("\(workspacePath)/.agents/rules", true, "Workspace")
        ]
        let fm = FileManager.default
        for (linuxDir, isRule, scope) in scanDirs {
            let hostDir = RootfsManager.shared.hostURL(forLinuxPath: linuxDir)
            guard let children = try? fm.contentsOfDirectory(at: hostDir, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for child in children {
                var isDir: ObjCBool = false
                fm.fileExists(atPath: child.path, isDirectory: &isDir)
                if isDir.boolValue && !isRule {
                    let skillFile = child.appendingPathComponent("SKILL.md")
                    if fm.fileExists(atPath: skillFile.path) {
                        let content = (try? String(contentsOf: skillFile, encoding: .utf8)) ?? ""
                        let desc = extractFrontmatterValue("description", from: content) ?? "Custom skill"
                        items.append(SkillItem(id: skillFile.path, name: child.lastPathComponent, description: desc, path: skillFile, isRule: false, scope: scope))
                    }
                } else if child.pathExtension.lowercased() == "md" {
                    let content = (try? String(contentsOf: child, encoding: .utf8)) ?? ""
                    let desc = extractFrontmatterValue("description", from: content) ?? String(content.prefix(80))
                    items.append(SkillItem(id: child.path, name: child.deletingPathExtension().lastPathComponent, description: desc, path: child, isRule: isRule, scope: scope))
                }
            }
        }
        return items.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    func createSkillOrRule(name: String, description: String, body: String, isRule: Bool) throws {
        let slug = name.lowercased().replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !slug.isEmpty else { return }

        let linuxPath = isRule
            ? "/root/.gemini/antigravity-cli/rules/\(slug).md"
            : "/root/.gemini/antigravity-cli/skills/\(slug)/SKILL.md"
        let hostURL = RootfsManager.shared.hostURL(forLinuxPath: linuxPath)
        try FileManager.default.createDirectory(at: hostURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let md = """
        ---
        name: \(slug)
        description: \(description)
        ---

        \(body)
        """
        try md.write(to: hostURL, atomically: true, encoding: .utf8)
        RootfsManager.shared.ensureParentDirsInMetaDB(for: linuxPath)
        RootfsManager.shared.ensureFakefsMetadata(for: linuxPath, isDirectory: false, mode: 0o100644)
    }

    private func extractFrontmatterValue(_ key: String, from md: String) -> String? {
        for line in md.components(separatedBy: .newlines).prefix(20) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("\(key):") {
                return String(trimmed.dropFirst(key.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            }
        }
        return nil
    }

    // MARK: - External iOS Mounted Folders

    func addMountedFolder(url: URL, readOnly: Bool) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let safeName = url.lastPathComponent.replacingOccurrences(of: " ", with: "_")
        let linuxPath = "/var/antigravity/mounts/\(safeName)"
        let entry = MountedFolderEntry(name: url.lastPathComponent, linuxPath: linuxPath, bookmarkData: bookmark, readOnly: readOnly)
        if accessing { activeSecurityURLs[entry.id] = url }

        RootfsManager.shared.ensureParentDirsInMetaDB(for: linuxPath)
        if ISHKernel.shared.isBooted {
            _ = ISHKernel.shared.bindMountPath(linuxPath, toHostPath: url.path, readOnly: readOnly)
        }
        mountedFolders.append(entry)
        saveMountedFolders()
    }

    func removeMountedFolder(_ entry: MountedFolderEntry) {
        if ISHKernel.shared.isBooted {
            _ = ISHKernel.shared.bindUnmountPath(entry.linuxPath)
        }
        if let url = activeSecurityURLs.removeValue(forKey: entry.id) {
            url.stopAccessingSecurityScopedResource()
        }
        mountedFolders.removeAll { $0.id == entry.id }
        saveMountedFolders()
    }

    func reapplyMountedFolders() {
        guard ISHKernel.shared.isBooted else { return }
        for entry in mountedFolders {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: entry.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            if url.startAccessingSecurityScopedResource() {
                activeSecurityURLs[entry.id] = url
            }
            RootfsManager.shared.ensureParentDirsInMetaDB(for: entry.linuxPath)
            _ = ISHKernel.shared.bindMountPath(entry.linuxPath, toHostPath: url.path, readOnly: entry.readOnly)
        }
    }

    private func loadMountedFolders() {
        guard let data = UserDefaults.standard.data(forKey: mountsStorageKey),
              let decoded = try? JSONDecoder().decode([MountedFolderEntry].self, from: data) else { return }
        mountedFolders = decoded
    }

    private func saveMountedFolders() {
        if let data = try? JSONEncoder().encode(mountedFolders) {
            UserDefaults.standard.set(data, forKey: mountsStorageKey)
        }
    }

    // MARK: - Shell Utility

    func runShellCommand(_ command: String, timeout: TimeInterval = 60) async -> ISHShellExecutionResult {
        await Task.detached(priority: .userInitiated) {
            ISHShellExecutor.executeCommandSync(command, timeout: timeout, lineCallback: nil)
        }.value
    }
}

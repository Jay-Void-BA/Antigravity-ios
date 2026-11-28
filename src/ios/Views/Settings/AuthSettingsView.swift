//
//  AuthSettingsView.swift
//  Antigravity for iOS — Google OAuth, SSH manual code, Gemini API Key, and token import
//

import SwiftUI
import UniformTypeIdentifiers

struct AuthSettingsView: View {
    @ObservedObject private var manager = AntigravityManager.shared
    @State private var apiKey = ""
    @State private var customBaseURL = ""
    @State private var manualCode = ""
    @State private var showTokenImporter = false
    @State private var alertMessage: String?

    var body: some View {
        List {
            Section("Current Status") {
                HStack {
                    Text("Authentication")
                    Spacer()
                    Text(manager.authStatusLabel)
                        .foregroundStyle(manager.isAuthenticated ? .green : .orange)
                }
                if let tier = AntigravityACPClient.shared.tierInfo {
                    LabeledContent("Plan Tier", value: tier.name)
                }
            }

            Section {
                Button {
                    Task { await manager.startGoogleOAuthLogin(manualCodeFlow: false) }
                } label: {
                    HStack {
                        Image(systemName: "globe").foregroundStyle(.blue)
                        Text("Sign in with Google (Browser)")
                        Spacer()
                        if manager.isLoginInProgress { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(manager.isLoginInProgress)

                Button {
                    Task { await manager.startGoogleOAuthLogin(manualCodeFlow: true) }
                } label: {
                    HStack {
                        Image(systemName: "key.horizontal").foregroundStyle(.indigo)
                        Text("Sign in with Google (Manual Code)")
                    }
                }
                .disabled(manager.isLoginInProgress)

                if manager.isLoginInProgress {
                    VStack(alignment: .leading, spacing: 8) {
                        if let msg = manager.loginPromptMessage {
                            Text(msg)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            TextField("Paste authorization code...", text: $manualCode)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(.body, design: .monospaced))
                            Button("Submit") {
                                manager.submitOAuthAuthorizationCode(manualCode)
                                manualCode = ""
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button("Cancel Login", role: .destructive) {
                            manager.cancelOAuthLogin()
                        }
                        .font(.caption)
                    }
                }

                Button {
                    showTokenImporter = true
                } label: {
                    Label("Import antigravity-oauth-token File", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("Google Account (OAuth)")
            } footer: {
                Text("Runs `agy acp --login` inside Alpine Linux. Browser mode redirects straight back to localhost inside iSH; Manual Code mode lets you paste the verification code from Safari. You can also import an existing `~/.gemini/antigravity-cli/antigravity-oauth-token` file.")
            }

            Section {
                SecureField("GEMINI_API_KEY", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                TextField("Custom Base URL (optional)", text: $customBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.system(.body, design: .monospaced))
                Button("Save & Activate Gemini API Key") {
                    manager.configureGeminiAPIKey(apiKey, customBaseURL: customBaseURL)
                    alertMessage = AppLocalized("Gemini API Key saved and Gemini provider enabled.")
                }
                .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Gemini API Key")
            } footer: {
                Text("Use your own API key from Google AI Studio (or a Gemini-compatible endpoint via GOOGLE_GEMINI_BASE_URL) without a Google account session.")
            }

            if manager.isAuthenticated {
                Section {
                    Button("Sign Out & Clear Credentials", role: .destructive) {
                        Task { await manager.signOut() }
                    }
                }
            }
        }
        .navigationTitle(AppLocalized("Antigravity Account"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            manager.refreshLocalStatus()
            apiKey = EnvVarStore.shared.value(forKey: "GEMINI_API_KEY") ?? ""
            customBaseURL = EnvVarStore.shared.value(forKey: "GOOGLE_GEMINI_BASE_URL") ?? ""
        }
        .fileImporter(isPresented: $showTokenImporter, allowedContentTypes: [.data, .item]) { result in
            switch result {
            case .success(let url):
                do {
                    try manager.importOAuthTokenFile(from: url)
                    alertMessage = AppLocalized("OAuth token imported successfully!")
                } catch {
                    alertMessage = AppLocalized("Import failed: %@", error.localizedDescription)
                }
            case .failure(let err):
                alertMessage = err.localizedDescription
            }
        }
        .alert("Account", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }
}

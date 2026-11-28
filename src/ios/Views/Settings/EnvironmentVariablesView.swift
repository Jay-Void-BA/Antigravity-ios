//
//  EnvironmentVariablesView.swift
//  Antigravity for iOS — Manage environment variables injected into iSH & agy
//

import SwiftUI

struct EnvironmentVariablesView: View {
    @ObservedObject private var store = EnvVarStore.shared
    @State private var showAdd = false
    @State private var newKey = ""
    @State private var newValue = ""
    @State private var newIsSecret = false

    var body: some View {
        List {
            if store.items.isEmpty {
                Section {
                    Text("No custom environment variables configured. Common examples: HTTP_PROXY, HTTPS_PROXY, GEMINI_API_KEY, GH_TOKEN.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Variables") {
                    ForEach($store.items) { $item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.key)
                                    .font(.subheadline.weight(.semibold).monospaced())
                                Text(item.isSecret ? String(repeating: "•", count: min(16, max(6, item.value.count))) : item.value)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: $item.isEnabled).labelsHidden()
                        }
                    }
                    .onDelete { offsets in
                        store.items.remove(atOffsets: offsets)
                    }
                }
            }
        }
        .navigationTitle(AppLocalized("Environment Variables"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAdd = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showAdd) {
            NavigationStack {
                Form {
                    TextField("KEY (e.g. HTTPS_PROXY)", text: $newKey)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                    TextField("Value", text: $newValue)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                    Toggle("Mask as Secret", isOn: $newIsSecret)
                }
                .navigationTitle("Add Variable")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Cancel") { showAdd = false } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add") {
                            let k = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !k.isEmpty {
                                store.setValue(newValue, forKey: k, isSecret: newIsSecret)
                            }
                            newKey = ""; newValue = ""; newIsSecret = false
                            showAdd = false
                        }
                        .disabled(newKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

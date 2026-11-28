//
//  SkillsManagementView.swift
//  Antigravity for iOS — Manage Antigravity Skills & Rules (~/.gemini/antigravity-cli/skills & rules)
//

import SwiftUI

struct SkillsManagementView: View {
    @State private var items: [SkillItem] = []
    @State private var showAddSheet = false
    @State private var selectedFile: SkillItem?

    var body: some View {
        List {
            let skills = items.filter { !$0.isRule }
            let rules = items.filter { $0.isRule }

            Section("Skills (\(skills.count))") {
                if skills.isEmpty {
                    Text("No custom skills yet. Tap + to create one.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(skills) { item in
                        skillRow(item)
                    }
                }
            }

            Section("Rules (\(rules.count))") {
                if rules.isEmpty {
                    Text("No custom rules yet.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(rules) { item in
                        skillRow(item)
                    }
                }
            }
        }
        .navigationTitle(AppLocalized("Skills & Rules"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAddSheet = true } label: { Image(systemName: "plus") }
            }
        }
        .onAppear { reload() }
        .sheet(isPresented: $showAddSheet) {
            NewSkillSheet { reload() }
        }
        .sheet(item: $selectedFile) { item in
            SkillFileViewer(item: item) { reload() }
        }
    }

    private func skillRow(_ item: SkillItem) -> some View {
        Button { selectedFile = item } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Spacer()
                    Text(item.scope)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                Text(item.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func reload() {
        items = AntigravityManager.shared.loadSkillsAndRules(workspacePath: AppSettings.shared.defaultWorkspace)
    }
}

private struct NewSkillSheet: View {
    let onCreated: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var instructions = ""
    @State private var isRule = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $isRule) {
                    Text("Skill (SKILL.md)").tag(false)
                    Text("Rule (.md)").tag(true)
                }
                .pickerStyle(.segmented)

                TextField("Name (e.g. python-helper)", text: $name)
                    .textInputAutocapitalization(.never)
                TextField("Short description", text: $description)
                Section("Instructions (Markdown)") {
                    TextEditor(text: $instructions)
                        .frame(minHeight: 180)
                        .font(.system(size: 13, design: .monospaced))
                }
            }
            .navigationTitle(isRule ? "New Rule" : "New Skill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Create") {
                        try? AntigravityManager.shared.createSkillOrRule(
                            name: name, description: description, body: instructions, isRule: isRule
                        )
                        onCreated()
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

private struct SkillFileViewer: View {
    let item: SkillItem
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var content = ""

    var body: some View {
        NavigationStack {
            TextEditor(text: $content)
                .font(.system(size: 13, design: .monospaced))
                .padding(8)
                .navigationTitle(item.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") {
                            try? content.write(to: item.path, atomically: true, encoding: .utf8)
                            onSaved()
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
                .onAppear { content = (try? String(contentsOf: item.path, encoding: .utf8)) ?? "" }
        }
    }
}

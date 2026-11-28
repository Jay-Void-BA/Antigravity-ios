//
//  MCPIntegrationsView.swift
//  Antigravity for iOS — Manage MCP servers in ~/.gemini/antigravity-cli/settings.json
//

import SwiftUI

struct MCPIntegrationsView: View {
    @State private var servers: [MCPServerConfig] = []
    @State private var showAddSheet = false
    @State private var editingServer: MCPServerConfig?

    var body: some View {
        List {
            if servers.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No MCP Servers Configured")
                            .font(.headline)
                        Text("Add local stdio commands or remote HTTP/SSE MCP endpoints for Antigravity to use.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            } else {
                Section("Configured Servers") {
                    ForEach($servers) { $srv in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(srv.name).font(.subheadline.weight(.semibold))
                                Text(srv.transport == "stdio" ? "\(srv.command) \(srv.args.joined(separator: " "))" : srv.url)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: $srv.enabled)
                                .labelsHidden()
                                .onChange(of: srv.enabled) { _ in save() }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { editingServer = srv }
                    }
                    .onDelete { idxs in
                        servers.remove(atOffsets: idxs)
                        save()
                    }
                }
            }
        }
        .navigationTitle(AppLocalized("MCP Integrations"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAddSheet = true } label: { Image(systemName: "plus") }
            }
        }
        .onAppear { servers = AntigravityManager.shared.loadMCPServers() }
        .sheet(isPresented: $showAddSheet) {
            MCPServerFormSheet(existing: nil) { newSrv in
                servers.append(newSrv)
                save()
            }
        }
        .sheet(item: $editingServer) { srv in
            MCPServerFormSheet(existing: srv) { updated in
                if let idx = servers.firstIndex(where: { $0.name == srv.name }) {
                    servers[idx] = updated
                }
                save()
            }
        }
    }

    private func save() {
        AntigravityManager.shared.saveMCPServers(servers)
        AntigravityACPClient.shared.stop()
    }
}

private struct MCPServerFormSheet: View {
    let existing: MCPServerConfig?
    let onSave: (MCPServerConfig) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var transport = "stdio"
    @State private var command = ""
    @State private var argsText = ""
    @State private var url = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("Name (e.g. filesystem)", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Transport", selection: $transport) {
                        Text("stdio (Local Alpine)").tag("stdio")
                        Text("HTTP").tag("http")
                        Text("SSE").tag("sse")
                    }
                }

                if transport == "stdio" {
                    Section("Command") {
                        TextField("Executable (e.g. python3)", text: $command)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                        TextField("Arguments (space separated)", text: $argsText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                    }
                } else {
                    Section("Endpoint") {
                        TextField("https://mcp.example.com/sse", text: $url)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.system(.body, design: .monospaced))
                    }
                }
            }
            .navigationTitle(existing == nil ? "Add MCP Server" : "Edit MCP Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        let args = argsText.split(separator: " ").map(String.init)
                        let cfg = MCPServerConfig(
                            name: name.trimmingCharacters(in: .whitespaces),
                            transport: transport,
                            command: command.trimmingCharacters(in: .whitespaces),
                            args: args,
                            url: url.trimmingCharacters(in: .whitespaces),
                            env: existing?.env ?? [:],
                            enabled: existing?.enabled ?? true
                        )
                        onSave(cfg)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let e = existing {
                    name = e.name
                    transport = e.transport
                    command = e.command
                    argsText = e.args.joined(separator: " ")
                    url = e.url
                }
            }
        }
    }
}

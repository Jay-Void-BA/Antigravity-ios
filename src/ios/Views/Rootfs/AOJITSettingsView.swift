//
//  AOJITSettingsView.swift
//  Antigravity for iOS — AOJIT AOT acceleration toggle & `/proc/ish/jit` diagnostics
//

import SwiftUI

struct AOJITSettingsSection: View {
    @State private var enabled = ISHKernel.isAOJITEnabled()

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { enabled },
                set: { newVal in
                    enabled = newVal
                    ISHKernel.setAOJITEnabled(newVal)
                }
            )) {
                Label {
                    Text("AOJIT Acceleration")
                } icon: {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(.purple, in: Circle())
                }
            }

            NavigationLink("JIT / AOT Status Report") {
                AOJITReportView()
            }
        } header: {
            Text("Execution Engine")
        } footer: {
            Text("When linked with ahead-of-time translated images, AOJIT executes matching Linux guest blocks natively without JIT entitlements.")
        }
    }
}

struct AOJITReportView: View {
    @State private var report = ""

    var body: some View {
        ScrollView {
            Text(report.isEmpty ? "Kernel not booted or no report available." : report)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("AOJIT Status")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh") { report = ISHKernel.aojitStatusReport() }
            }
        }
        .onAppear { report = ISHKernel.aojitStatusReport() }
    }
}

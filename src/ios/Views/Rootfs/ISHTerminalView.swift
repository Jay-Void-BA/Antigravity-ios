//
//  ISHTerminalView.swift
//  Antigravity for iOS — Full Alpine Linux aarch64 interactive terminal (adapted from OpenMinis, GPL-3.0)
//

import SwiftUI
import UIKit

struct ISHTerminalView: View {
    var showCloseButton: Bool = false
    var initCommand: String? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = ISHTerminalViewModel()
    @State private var showFileBrowser = false
    @State private var showRootfsManagement = false
    @State private var ctrlActive = false
    @State private var keyboardActive = true
    @State private var softwareKeyboardVisible = false
    @State private var linkPreviewURL: URL?

    private var isSheetPresented: Bool { showFileBrowser || showRootfsManagement || linkPreviewURL != nil }

    var body: some View {
        ZStack {
            TerminalCanvasView(
                emulator: viewModel.emulator,
                onResize: { cols, rows in viewModel.handleResize(cols: cols, rows: rows) },
                onPaste: { data in viewModel.sendInput(data) },
                onTap: {
                    if softwareKeyboardVisible {
                        keyboardActive = false
                    } else if keyboardActive {
                        keyboardActive = false
                        DispatchQueue.main.async { keyboardActive = true }
                    } else {
                        keyboardActive = true
                    }
                },
                onDoubleTap: {
                    viewModel.sendInput(Data([0x09]))
                }
            )

            TerminalInputView(
                onInput: { data in viewModel.sendInput(data) },
                applicationCursorKeys: viewModel.emulator.applicationCursorKeys,
                isActive: $keyboardActive,
                ctrlActive: $ctrlActive,
                isTerminalVisible: !isSheetPresented
            )
            .frame(width: 1, height: 1)
            .opacity(0)
        }
        .ignoresSafeArea(.keyboard)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TerminalKeyboardAccessory(
                onInput: { data in viewModel.sendInput(data) },
                ctrlActive: $ctrlActive,
                onShowFileBrowser: { showFileBrowser = true },
                onShowRootfsManagement: { showRootfsManagement = true },
                keyboardActive: $keyboardActive,
                softwareKeyboardVisible: softwareKeyboardVisible,
                onPaste: {
                    guard let text = UIPasteboard.general.string, !text.isEmpty,
                          let data = text.data(using: .utf8) else { return }
                    viewModel.sendInput(data)
                }
            )
        }
        .background(Color.black)
        .navigationTitle("Alpine Shell")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showCloseButton {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    if let data = "agy\n".data(using: .utf8) {
                        viewModel.sendInput(data)
                    }
                } label: {
                    Label("agy", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                }
                Button {
                    viewModel.clearScreen()
                } label: {
                    Image(systemName: "paintbrush")
                }
            }
        }
        .onAppear {
            OpenURLBroker.shared.terminalVisible = true
            viewModel.startShell(initCommand: initCommand)
        }
        .onDisappear {
            OpenURLBroker.shared.terminalVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            softwareKeyboardVisible = true
            if !isSheetPresented { keyboardActive = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            softwareKeyboardVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !isSheetPresented { keyboardActive = true }
        }
        .sheet(isPresented: $showFileBrowser) {
            NavigationStack { FileBrowserView(rootPath: RootfsManager.shared.dataPath, rootLabel: "/") }
        }
        .sheet(isPresented: $showRootfsManagement) {
            NavigationStack { RootfsManagementView() }
        }
        .onReceive(OpenURLBroker.shared.$pendingURL.compactMap { $0 }) { url in
            if OpenURLBroker.isWebScheme(url.scheme), linkPreviewURL?.absoluteString != url.absoluteString {
                linkPreviewURL = url
            }
            OpenURLBroker.shared.consume()
        }
        .sheet(item: $linkPreviewURL) { url in
            SafariSheetView(url: url).ignoresSafeArea()
        }
    }
}

final class ISHTerminalViewModel: ObservableObject {
    let emulator = TerminalEmulator()
    private let logger = AppLogger(category: "ISHTerminal")
    private let inputQueue = DispatchQueue(label: "io.github.jayvoidba.antigravity.terminal.input")

    private var isShellStarted = false
    private static var generationCounter = 0
    private static var currentOwnerGeneration = 0
    private static let generationLock = NSLock()
    private var myGeneration = 0

    deinit {
        Self.generationLock.lock()
        let owner = Self.currentOwnerGeneration
        Self.generationLock.unlock()
        if owner == myGeneration && myGeneration != 0 {
            ISHKernel.shared.outputCallback = nil
        }
    }

    private func setupOutputCallback() {
        let emu = self.emulator
        Self.generationLock.lock()
        Self.generationCounter += 1
        let gen = Self.generationCounter
        Self.currentOwnerGeneration = gen
        Self.generationLock.unlock()
        myGeneration = gen

        let lock = NSLock()
        var pending = Data()
        ISHKernel.shared.outputCallback = { data in
            lock.lock()
            let wasEmpty = pending.isEmpty
            pending.append(data)
            lock.unlock()
            guard wasEmpty else { return }
            DispatchQueue.main.async {
                lock.lock()
                let chunk = pending
                pending.removeAll(keepingCapacity: true)
                lock.unlock()
                guard !chunk.isEmpty else { return }
                emu.feed(chunk)
            }
        }
        emulator.onResponse = { [weak self] data in
            self?.sendInput(data)
        }
    }

    func startShell(initCommand: String? = nil) {
        setupOutputCallback()
        guard !isShellStarted else { return }
        isShellStarted = true

        if ISHKernel.shared.isBooted && RootfsManager.shared.didResetWhileBooted {
            isShellStarted = false
            let msg = "\r\nThe Linux environment was reset. Restart the app to reinstall before using the terminal.\r\n"
            if let d = msg.data(using: .utf8) { emulator.feed(d) }
            return
        }

        if !ISHKernel.shared.isBooted {
            do {
                try RootfsManager.shared.installIfNeeded()
            } catch {
                if let d = "Failed to install rootfs: \(error.localizedDescription)\r\n".data(using: .utf8) {
                    emulator.feed(d)
                }
                return
            }
            ISHKernel.shared.customResolvConfProvider = { ContainerDnsSettings.customResolvConf() }
            let err = ISHKernel.shared.boot(withRootPath: RootfsManager.shared.rootfsPath.path)
            if err < 0 {
                if let d = "Failed to boot kernel: \(err)\r\n".data(using: .utf8) { emulator.feed(d) }
                return
            }
            RootfsManager.shared.applyDefaultMountOverlay()
        }

        ISHKernel.shared.customEnvironment = EnvVarStore.shared.allAsDict()
        let err = ISHKernel.shared.executeCommand(["/bin/sh", "-l"])
        if err < 0 {
            if let d = "Failed to start /bin/sh: \(err)\r\n".data(using: .utf8) { emulator.feed(d) }
            return
        }
        logger.info("Interactive Alpine shell started")

        if let cmd = initCommand, !cmd.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                if let data = "\(cmd)\n".data(using: .utf8) {
                    self?.sendInput(data)
                }
            }
        }
    }

    func sendInput(_ data: Data) {
        inputQueue.async {
            ISHKernel.shared.sendInput(data)
        }
    }

    func clearScreen() {
        if let d = "clear\n".data(using: .utf8) { sendInput(d) }
        emulator.activeBuffer.clearScrollback()
    }

    func handleResize(cols: Int, rows: Int) {
        emulator.resize(cols: cols, rows: rows)
        ISHKernel.shared.setTerminalSize(Int32(cols), rows: Int32(rows))
    }
}

struct QuickCommandButton: View {
    let label: String
    let icon: String
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.caption)
                Text(label).font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? Color.blue : Color(white: 0.25))
            .foregroundColor(isActive ? .white : .green)
            .cornerRadius(6)
        }
    }
}

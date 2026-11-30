//
//  OpenURLBroker.swift
//  Antigravity for iOS — Routes URLs opened inside iSH (OAuth login links, browser links)
//  to an in-app SFSafariViewController or external browser.
//

import Foundation
import SwiftUI
import SafariServices
import Darwin

#if compiler(>=6.0)
extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
#else
extension URL: Identifiable {
    public var id: String { absoluteString }
}
#endif

final class OpenURLBroker: ObservableObject {
    static let shared = OpenURLBroker()
    private let logger = AppLogger(category: "OpenURLBroker")

    @Published var pendingURL: URL?
    @Published var terminalVisible: Bool = false

    private var watchTimer: DispatchSourceTimer?
    private var lastBridgeTimestamp: Date = .distantPast
    private var lastURLString: String = ""
    private lazy var bridgeURL: URL = RootfsManager.shared.dataPath.appendingPathComponent("tmp/.agy-open-url")
    private lazy var bridgePath: String = bridgeURL.path

    private init() {}

    static func isWebScheme(_ scheme: String?) -> Bool {
        guard let s = scheme?.lowercased() else { return false }
        return s == "http" || s == "https"
    }

    static func isSupportedScheme(_ scheme: String?) -> Bool {
        isWebScheme(scheme)
    }

    func offer(_ url: URL) {
        guard Self.isSupportedScheme(url.scheme) else { return }
        DispatchQueue.main.async {
            self.logger.info("Offering URL to in-app browser: \(url.host ?? url.absoluteString)")
            self.pendingURL = url
        }
    }

    func consume() {
        DispatchQueue.main.async {
            self.pendingURL = nil
        }
    }

    /// Watches `<rootfs>/data/tmp/.agy-open-url` written by `/usr/local/bin/agy-open`
    /// so OAuth sign-in URLs launched by headless/ACP `agy` immediately open in Safari sheet.
    func startWatchingGuestBridgeFile() {
        guard watchTimer == nil else { return }
        _ = bridgePath
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            self?.pollBridgeFile()
        }
        timer.resume()
        watchTimer = timer
    }

    private func pollBridgeFile() {
        guard access(bridgePath, F_OK) == 0 else { return }
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: bridgePath),
              let mdate = attrs[.modificationDate] as? Date,
              mdate > lastBridgeTimestamp,
              let raw = try? String(contentsOf: bridgeURL, encoding: .utf8) else {
            return
        }
        lastBridgeTimestamp = mdate
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lastURLString, let url = URL(string: trimmed) else { return }
        lastURLString = trimmed
        try? fm.removeItem(at: bridgeURL)
        offer(url)
    }
}

struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        let vc = SFSafariViewController(url: url, configuration: config)
        vc.dismissButtonStyle = .done
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

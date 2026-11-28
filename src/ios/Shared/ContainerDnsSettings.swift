//
//  ContainerDnsSettings.swift
//  Antigravity for iOS — Auto / Custom DNS settings + NWPathMonitor refresh
//

import Foundation
import Network
import Darwin

enum ContainerDnsSettings {
    enum Mode: String, CaseIterable {
        case auto
        case custom
    }

    static let modeKey = "containerDns.mode"
    static let serversKey = "containerDns.servers"

    struct Parsed {
        let servers: [String]
        let invalid: [String]
    }

    static func parse(_ raw: String) -> Parsed {
        let tokens = raw.components(separatedBy: CharacterSet(charactersIn: "\n\r, \t"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var valid: [String] = []
        var bad: [String] = []
        for tok in tokens {
            if isValidIP(tok) {
                if !valid.contains(tok) { valid.append(tok) }
            } else {
                bad.append(tok)
            }
        }
        return Parsed(servers: valid, invalid: bad)
    }

    static func isValidIP(_ s: String) -> Bool {
        var addr4 = in_addr()
        if inet_pton(AF_INET, s, &addr4) == 1 { return true }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, s, &addr6) == 1 { return true }
        return false
    }

    static func customResolvConf() -> String? {
        let modeRaw = UserDefaults.standard.string(forKey: modeKey) ?? Mode.auto.rawValue
        guard modeRaw == Mode.custom.rawValue else { return nil }
        let saved = UserDefaults.standard.string(forKey: serversKey) ?? ""
        let servers = parse(saved).servers
        guard !servers.isEmpty else { return nil }
        return servers.prefix(3).map { "nameserver \($0)" }.joined(separator: "\n") + "\n"
    }
}

final class NetworkMonitor {
    static let shared = NetworkMonitor()
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "io.github.jayvoidba.antigravity.netmon")
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { _ in
            if ISHKernel.shared.isBooted {
                ISHKernel.shared.refreshDns()
            }
        }
        monitor.start(queue: queue)
    }
}

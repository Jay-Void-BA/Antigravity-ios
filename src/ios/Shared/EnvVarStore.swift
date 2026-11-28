//
//  EnvVarStore.swift
//  Antigravity for iOS — User-managed environment variables injected into iSH & agy
//

import Foundation
import Combine
import Security

struct EnvVarItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var key: String
    var value: String
    var isEnabled: Bool = true
    var isSecret: Bool = false
}

final class EnvVarStore: ObservableObject {
    static let shared = EnvVarStore()

    @Published var items: [EnvVarItem] = [] {
        didSet { save() }
    }

    private let storageKey = "antigravity.envVars.v1"
    private let logger = AppLogger(category: "Environment")

    private init() {
        var request = keychainKey
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var stored: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &stored)
        if status == errSecSuccess, let data = stored as? Data,
           let decoded = try? JSONDecoder().decode([EnvVarItem].self, from: data) {
            items = decoded
            UserDefaults.standard.removeObject(forKey: storageKey)
        } else if status == errSecItemNotFound,
                  let data = UserDefaults.standard.data(forKey: storageKey),
                  let decoded = try? JSONDecoder().decode([EnvVarItem].self, from: data) {
            items = decoded
            if writeToKeychain(data) {
                UserDefaults.standard.removeObject(forKey: storageKey)
            }
        } else if status != errSecItemNotFound {
            logger.warning("Environment variables could not be loaded from Keychain")
        }
        syncToKernel()
    }

    func allAsDict() -> [String: String] {
        var dict: [String: String] = [:]
        for item in items where item.isEnabled {
            let k = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { continue }
            dict[k] = item.value
        }
        return dict
    }

    func setValue(_ value: String, forKey key: String, isSecret: Bool = false) {
        if let idx = items.firstIndex(where: { $0.key == key }) {
            var item = items[idx]
            item.value = value
            item.isEnabled = true
            item.isSecret = isSecret
            items[idx] = item
        } else {
            items.append(EnvVarItem(key: key, value: value, isEnabled: true, isSecret: isSecret))
        }
    }

    func remove(key: String) {
        items.removeAll { $0.key == key }
    }

    func value(forKey key: String) -> String? {
        items.first(where: { $0.key == key && $0.isEnabled })?.value
    }

    func syncToKernel() {
        ISHKernel.shared.customEnvironment = allAsDict()
    }

    private var keychainKey: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.jayvoidba.antigravity.environment",
            kSecAttrAccount as String: storageKey
        ]
    }

    private func writeToKeychain(_ data: Data) -> Bool {
        let key = keychainKey
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updated = SecItemUpdate(key as CFDictionary, attrs as CFDictionary)
        let status = updated == errSecItemNotFound
            ? SecItemAdd(key.merging(attrs) { _, new in new } as CFDictionary, nil)
            : updated
        if status != errSecSuccess {
            logger.warning("Environment variables could not be saved to Keychain (\(status))")
        }
        return status == errSecSuccess
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items), writeToKeychain(data) {
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
        syncToKernel()
    }
}

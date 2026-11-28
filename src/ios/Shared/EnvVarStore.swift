//
//  EnvVarStore.swift
//  Antigravity for iOS — User-managed environment variables injected into iSH & agy
//

import Foundation
import Combine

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

    private init() {
        load()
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
            items[idx].value = value
            items[idx].isEnabled = true
            items[idx].isSecret = isSecret
        } else {
            items.append(EnvVarItem(key: key, value: value, isEnabled: true, isSecret: isSecret))
        }
        syncToKernel()
    }

    func remove(key: String) {
        items.removeAll { $0.key == key }
        syncToKernel()
    }

    func value(forKey key: String) -> String? {
        items.first(where: { $0.key == key && $0.isEnabled })?.value
    }

    func syncToKernel() {
        ISHKernel.shared.customEnvironment = allAsDict()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([EnvVarItem].self, from: data) else {
            return
        }
        items = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        syncToKernel()
    }
}

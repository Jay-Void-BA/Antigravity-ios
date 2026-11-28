//
//  AppLocalization.swift
//  Antigravity for iOS — Live in-app i18n engine (adapted from OpenMinis, GPL-3.0)
//  Supports English, 简体中文, 繁體中文, 日本語, 한국어 + automatic system language.
//

import Foundation
import ObjectiveC

enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case japanese = "ja"
    case korean = "ko"

    var id: String { rawValue }

    /// Native display name shown in the language picker.
    var nativeTitle: String {
        switch self {
        case .system: return AppLocalized("Follow System")
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        }
    }

    var lprojCode: String? {
        self == .system ? nil : rawValue
    }

    var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        default: return Locale(identifier: rawValue)
        }
    }
}

// MARK: - Bundle Live Language Override

extension Bundle {
    private static var overrideBundleKey: UInt8 = 0
    private static var didSwizzle = false
    private static let swizzleLock = NSLock()

    /// The language-specific `.lproj` bundle currently active, or `nil` for system default.
    var languageBundle: Bundle? {
        get { objc_getAssociatedObject(self, &Self.overrideBundleKey) as? Bundle }
        set { objc_setAssociatedObject(self, &Self.overrideBundleKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Call once at app launch so SwiftUI `Text("...")` / `LocalizedStringKey` and UIKit
    /// immediately honor the in-app language picker without restarting the app.
    static func enableLanguageOverride() {
        swizzleLock.lock()
        defer { swizzleLock.unlock() }
        guard !didSwizzle else { return }
        didSwizzle = true

        guard let original = class_getInstanceMethod(Bundle.self, #selector(localizedString(forKey:value:table:))),
              let swizzled = class_getInstanceMethod(Bundle.self, #selector(agy_overrideLocalizedString(forKey:value:table:))) else {
            return
        }
        method_exchangeImplementations(original, swizzled)
    }

    @objc private func agy_overrideLocalizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if self == Bundle.main, let bundle = languageBundle {
            return bundle.agy_overrideLocalizedString(forKey: key, value: value, table: tableName)
        }
        return agy_overrideLocalizedString(forKey: key, value: value, table: tableName)
    }

    /// Switches the active `.lproj` bundle at runtime. Pass `nil`, `""`, or `"system"` for system default.
    static func setLanguage(_ code: String?) {
        LocalizedStringCache.clear()
        guard let code, !code.isEmpty, code != "system",
              let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            Bundle.main.languageBundle = nil
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            return
        }
        Bundle.main.languageBundle = bundle
        UserDefaults.standard.set([code], forKey: "AppleLanguages")
    }
}

enum AppBundle {
    static var current: Bundle {
        Bundle.main.languageBundle ?? Bundle.main
    }
}

enum LocalizedStringCache {
    private static let lock = NSLock()
    private static var table: [String: String] = [:]
    private static var tableBundle: ObjectIdentifier?
    private static let capacity = 4096

    static func lookup(_ key: String, bundle: Bundle) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard tableBundle == ObjectIdentifier(bundle) else { return nil }
        return table[key]
    }

    static func store(_ value: String, for key: String, bundle: Bundle) {
        lock.lock(); defer { lock.unlock() }
        let id = ObjectIdentifier(bundle)
        if tableBundle != id || table.count >= capacity {
            table.removeAll(keepingCapacity: true)
            tableBundle = id
        }
        table[key] = value
    }

    static func clear() {
        lock.lock(); defer { lock.unlock() }
        table.removeAll(keepingCapacity: true)
        tableBundle = nil
    }
}

/// Returns the localized string for `key` using the active in-app language bundle.
func AppLocalized(_ key: String) -> String {
    let bundle = AppBundle.current
    if let hit = LocalizedStringCache.lookup(key, bundle: bundle) {
        return hit
    }
    let resolved = bundle.localizedString(forKey: key, value: nil, table: nil)
    LocalizedStringCache.store(resolved, for: key, bundle: bundle)
    return resolved
}

/// Formatted localized string helper (e.g. `AppLocalized("Latest official release: v%@", version)`).
func AppLocalized(_ key: String, _ firstArg: CVarArg, _ restArgs: CVarArg...) -> String {
    let format = AppLocalized(key)
    let allArgs: [CVarArg] = [firstArg] + restArgs
    return String(format: format, locale: AppSettings.shared.resolvedLocale, arguments: allArgs)
}

//
//  AppSettings.swift
//  Antigravity for iOS — App preferences (appearance, font scale, language, engine defaults)
//

import SwiftUI
import UIKit

enum AppAccentChoice: String, CaseIterable, Identifiable {
    case indigo, blue, purple, teal, green, orange, monochrome
    var id: String { rawValue }

    var title: String {
        switch self {
        case .indigo: return AppLocalized("Indigo")
        case .blue: return AppLocalized("Blue")
        case .purple: return AppLocalized("Purple")
        case .teal: return AppLocalized("Teal")
        case .green: return AppLocalized("Green")
        case .orange: return AppLocalized("Orange")
        case .monochrome: return AppLocalized("Monochrome")
        }
    }

    var color: Color {
        switch self {
        case .indigo: return .indigo
        case .blue: return .blue
        case .purple: return .purple
        case .teal: return .teal
        case .green: return .green
        case .orange: return .orange
        case .monochrome: return Color(UIColor.label)
        }
    }
}

enum EngineTransportMode: String, CaseIterable, Identifiable {
    case acp = "acp"
    case streamJSON = "stream-json"
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .acp: return AppLocalized("ACP Protocol (Recommended)")
        case .streamJSON: return AppLocalized("Headless Stream-JSON")
        }
    }

    var description: String {
        switch self {
        case .acp:
            return AppLocalized("Runs `agy acp` JSON-RPC server inside iSH-ARM64 with interactive Allow/Deny approvals, live models, thoughts, and image attachments.")
        case .streamJSON:
            return AppLocalized("Runs `agy --input-format stream-json --output-format stream-json` NDJSON pipeline inside iSH-ARM64.")
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @AppStorage("appearanceMode") var appearanceMode: Int = 0 // 0=System, 1=Light, 2=Dark
    @AppStorage("appLanguage") var appLanguage: String = AppLanguage.system.rawValue
    @AppStorage("accentChoice") var accentChoiceRaw: String = AppAccentChoice.indigo.rawValue
    @AppStorage("fontScale") var fontScale: Double = 1.0
    @AppStorage("fabOnLeft") var fabOnLeft: Bool = false
    @AppStorage("engineTransport") var engineTransportRaw: String = EngineTransportMode.acp.rawValue
    @AppStorage("defaultWorkspace") var defaultWorkspace: String = "/root/workspace"
    @AppStorage("autoScrollEnabled") var autoScrollEnabled: Bool = true
    @AppStorage("backgroundKeepAliveEnabled") var backgroundKeepAliveEnabled: Bool = true
    @AppStorage("liveActivitiesEnabled") var liveActivitiesEnabled: Bool = true
    @AppStorage("backgroundGovernorEnabled") var backgroundGovernorEnabled: Bool = true
    @AppStorage("notifyOnCompletion") var notifyOnCompletion: Bool = true
    @AppStorage("notifyOnPermission") var notifyOnPermission: Bool = true
    @AppStorage("autoSkipPermissions") var autoSkipPermissions: Bool = false

    @Published private(set) var languageRevision: Int = 0

    var selectedLanguage: AppLanguage {
        get { AppLanguage(rawValue: appLanguage) ?? .system }
        set {
            appLanguage = newValue.rawValue
            applyLanguage()
        }
    }

    var resolvedLocale: Locale {
        selectedLanguage.locale
    }

    func applyLanguage() {
        Bundle.setLanguage(selectedLanguage.lprojCode)
        languageRevision &+= 1
        objectWillChange.send()
    }

    var accentChoice: AppAccentChoice {
        get { AppAccentChoice(rawValue: accentChoiceRaw) ?? .indigo }
        set { accentChoiceRaw = newValue.rawValue; objectWillChange.send() }
    }

    var engineTransport: EngineTransportMode {
        get { EngineTransportMode(rawValue: engineTransportRaw) ?? .acp }
        set { engineTransportRaw = newValue.rawValue; objectWillChange.send() }
    }

    var preferredColorScheme: ColorScheme? {
        switch appearanceMode {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }
}

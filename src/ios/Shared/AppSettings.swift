//
//  AppSettings.swift
//  Antigravity for iOS — App preferences (appearance, font scale, language, engine defaults)
//

import SwiftUI

enum AppAccentChoice: String, CaseIterable, Identifiable {
    case indigo, blue, purple, teal, green, orange, monochrome
    var id: String { rawValue }

    var title: String {
        switch self {
        case .indigo: return "Indigo"
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .teal: return "Teal"
        case .green: return "Green"
        case .orange: return "Orange"
        case .monochrome: return "Monochrome"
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
        case .acp: return "ACP Protocol (Recommended)"
        case .streamJSON: return "Headless Stream-JSON"
        }
    }

    var description: String {
        switch self {
        case .acp:
            return "Runs `agy acp` JSON-RPC server inside iSH-ARM64 with interactive Allow/Deny approvals, live models, thoughts, and image attachments."
        case .streamJSON:
            return "Runs `agy --input-format stream-json --output-format stream-json` NDJSON pipeline inside iSH-ARM64."
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @AppStorage("appearanceMode") var appearanceMode: Int = 0 // 0=System, 1=Light, 2=Dark
    @AppStorage("appLanguage") var appLanguage: String = "system"
    @AppStorage("accentChoice") var accentChoiceRaw: String = AppAccentChoice.indigo.rawValue
    @AppStorage("fontScale") var fontScale: Double = 1.0
    @AppStorage("fabOnLeft") var fabOnLeft: Bool = false
    @AppStorage("engineTransport") var engineTransportRaw: String = EngineTransportMode.acp.rawValue
    @AppStorage("defaultWorkspace") var defaultWorkspace: String = "/root/workspace"
    @AppStorage("backgroundGovernorEnabled") var backgroundGovernorEnabled: Bool = true
    @AppStorage("notifyOnCompletion") var notifyOnCompletion: Bool = true
    @AppStorage("notifyOnPermission") var notifyOnPermission: Bool = true
    @AppStorage("autoSkipPermissions") var autoSkipPermissions: Bool = false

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

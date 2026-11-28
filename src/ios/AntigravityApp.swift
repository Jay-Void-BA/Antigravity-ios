//
//  AntigravityApp.swift
//  Antigravity for iOS — SwiftUI App entry point with live i18n bundle override
//

import SwiftUI

@main
struct AntigravityApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var settings = AppSettings.shared

    init() {
        Bundle.enableLanguageOverride()
        AppSettings.shared.applyLanguage()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.locale, settings.resolvedLocale)
                .id(settings.languageRevision)
        }
    }
}

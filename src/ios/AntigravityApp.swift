//
//  AntigravityApp.swift
//  Antigravity for iOS — SwiftUI App entry point
//

import SwiftUI

@main
struct AntigravityApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

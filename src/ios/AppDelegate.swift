//
//  AppDelegate.swift
//  Antigravity for iOS
//

import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Ignore SIGPIPE so closed guest pipes return EPIPE instead of killing the app
        signal(SIGPIPE, SIG_IGN)
        NotificationHelper.shared.configure()
        Task { @MainActor in
            LiveActivityManager.shared.cleanupStaleActivities()
        }
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        ChatViewModelStore.shared.checkpointAllActive()
        ChatStore.shared.flushTranscriptWrites()
        LiveActivityManager.shared.endAll()
        AntigravityACPClient.shared.stop()
    }
}

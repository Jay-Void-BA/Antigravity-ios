//
//  NotificationHelper.swift
//  Antigravity for iOS — Local notifications for background turn completion & approvals
//

import Foundation
import UserNotifications
import UIKit

final class NotificationHelper {
    static let shared = NotificationHelper()
    private init() {}

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notifyTurnFinished(title: String, preview: String) {
        guard AppSettings.shared.notifyOnCompletion else { return }
        DispatchQueue.main.async {
            guard UIApplication.shared.applicationState != .active else { return }
            let content = UNMutableNotificationContent()
            content.title = title.isEmpty ? "Antigravity" : title
            content.body = String(preview.prefix(160))
            content.sound = .default
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }
    }

    func notifyPermissionNeeded(toolTitle: String) {
        guard AppSettings.shared.notifyOnPermission else { return }
        DispatchQueue.main.async {
            guard UIApplication.shared.applicationState != .active else { return }
            let content = UNMutableNotificationContent()
            content.title = AppLocalized("Approval Needed")
            content.body = AppLocalized("Antigravity wants to run: %@", toolTitle)
            content.sound = .default
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }
    }
}

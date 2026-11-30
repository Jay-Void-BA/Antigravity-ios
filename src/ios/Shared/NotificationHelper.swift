//
//  NotificationHelper.swift
//  Antigravity for iOS — Local notifications for turn completion & interactive permission approvals
//

import Foundation
import Combine
import UserNotifications
import UIKit

final class NotificationHelper: NSObject, UNUserNotificationCenterDelegate, ObservableObject {
    static let shared = NotificationHelper()

    static let permissionCategoryId = "AGY_PERMISSION"
    static let allowActionId = "AGY_ALLOW"
    static let denyActionId = "AGY_DENY"

    @Published var pendingOpenSessionId: String?
    @MainActor var activeVisibleSessionId: String?

    private override init() {
        super.init()
    }

    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let allow = UNNotificationAction(
            identifier: Self.allowActionId,
            title: AppLocalized("Allow"),
            options: []
        )
        let deny = UNNotificationAction(
            identifier: Self.denyActionId,
            title: AppLocalized("Deny"),
            options: [.destructive]
        )
        let permissionCategory = UNNotificationCategory(
            identifier: Self.permissionCategoryId,
            actions: [allow, deny],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([permissionCategory])
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notifyTurnFinished(title: String, preview: String, sessionId: String? = nil) {
        guard AppSettings.shared.notifyOnCompletion else { return }
        DispatchQueue.main.async {
            guard UIApplication.shared.applicationState != .active else { return }
            let content = UNMutableNotificationContent()
            content.title = title.isEmpty ? "Antigravity" : title
            content.body = String(preview.prefix(160))
            content.sound = .default
            if let sessionId {
                content.threadIdentifier = sessionId
                content.userInfo = ["sessionId": sessionId]
            }
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }
    }

    func notifyPermissionNeeded(toolTitle: String, acpSessionId: String? = nil, permissionId: String? = nil) {
        guard AppSettings.shared.notifyOnPermission else { return }
        Task { @MainActor in
            let session = acpSessionId.flatMap { sid in
                ChatStore.shared.sessions.first(where: { $0.acpSessionId == sid })
            }
            // Suppress only when the user is already viewing this exact chat in the foreground.
            if UIApplication.shared.applicationState == .active,
               let localId = session?.id,
               localId == self.activeVisibleSessionId {
                return
            }

            let content = UNMutableNotificationContent()
            if let title = session?.title, !title.isEmpty {
                content.title = "\(AppLocalized("Approval Needed")) · \(title)"
            } else {
                content.title = AppLocalized("Approval Needed")
            }
            content.body = AppLocalized("Antigravity wants to run: %@", toolTitle)
            content.sound = .default
            content.categoryIdentifier = Self.permissionCategoryId
            content.interruptionLevel = .timeSensitive
            if let localId = session?.id {
                content.threadIdentifier = localId
            }

            var info: [String: Any] = [:]
            if let localId = session?.id { info["sessionId"] = localId }
            if let permissionId { info["permissionId"] = permissionId }
            if !info.isEmpty { content.userInfo = info }

            let requestId = permissionId.map { "agy-perm-\($0)" } ?? UUID().uuidString
            let req = UNNotificationRequest(identifier: requestId, content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(req)
        }
    }

    func removePermissionNotification(permissionId: String) {
        let requestId = "agy-perm-\(permissionId)"
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [requestId])
        center.removeDeliveredNotifications(withIdentifiers: [requestId])
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let actionId = response.actionIdentifier
        let permissionId = userInfo["permissionId"] as? String
        let sessionId = userInfo["sessionId"] as? String

        Task { @MainActor in
            if actionId == Self.allowActionId, let permissionId {
                AntigravityACPClient.shared.respondPendingPermission(idKey: permissionId, allow: true)
            } else if actionId == Self.denyActionId, let permissionId {
                AntigravityACPClient.shared.respondPendingPermission(idKey: permissionId, allow: false)
            } else if actionId == UNNotificationDefaultActionIdentifier, let sessionId {
                self.pendingOpenSessionId = sessionId
            }
            completionHandler()
        }
    }
}

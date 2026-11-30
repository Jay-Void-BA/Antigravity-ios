//
//  LiveActivityManager.swift
//  Antigravity for iOS — Drives iOS Live Activities (Dynamic Island & Lock Screen) for active turns
//

import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private let logger = AppLogger(category: "LiveActivity")
    private var lastUpdateAt: [String: Date] = [:]

    private init() {}

    func cleanupStaleActivities() {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { return }
        for activity in Activity<AntigravityActivityAttributes>.activities {
            Task {
                await activity.end(nil as ActivityContent<AntigravityActivityAttributes.ContentState>?, dismissalPolicy: .immediate)
            }
        }
        #endif
    }

    func startOrUpdate(
        sessionId: String,
        sessionTitle: String,
        phase: String,
        statusText: String,
        detailText: String,
        completedSteps: Int,
        totalSteps: Int,
        pendingApprovals: Int,
        urgent: Bool = false
    ) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *), AppSettings.shared.liveActivitiesEnabled else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let now = Date()
        if !urgent, let last = lastUpdateAt[sessionId], now.timeIntervalSince(last) < 1.2 {
            return
        }
        lastUpdateAt[sessionId] = now

        let state = AntigravityActivityAttributes.ContentState(
            phase: phase,
            statusText: String(statusText.prefix(80)),
            detailText: String(detailText.prefix(120)),
            completedSteps: completedSteps,
            totalSteps: totalSteps,
            pendingApprovals: pendingApprovals
        )
        let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(30 * 60))

        if let existing = existingActivity(for: sessionId) {
            Task {
                await existing.update(content)
            }
            return
        }

        let attributes = AntigravityActivityAttributes(
            sessionId: sessionId,
            sessionTitle: sessionTitle.isEmpty ? "Antigravity" : String(sessionTitle.prefix(48)),
            startedAt: now
        )
        do {
            _ = try Activity.request(attributes: attributes, content: content, pushType: nil)
        } catch {
            logger.warning("Failed to start Live Activity: \(error.localizedDescription)")
        }
        #endif
    }

    func end(
        sessionId: String,
        phase: String? = nil,
        statusText: String? = nil,
        detailText: String? = nil,
        completedSteps: Int = 0,
        totalSteps: Int = 0,
        immediate: Bool = false
    ) {
        lastUpdateAt.removeValue(forKey: sessionId)
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { return }
        guard let existing = existingActivity(for: sessionId) else { return }

        if immediate || phase == nil {
            Task {
                await existing.end(nil as ActivityContent<AntigravityActivityAttributes.ContentState>?, dismissalPolicy: .immediate)
            }
            return
        }

        let finalState = AntigravityActivityAttributes.ContentState(
            phase: phase ?? "done",
            statusText: String((statusText ?? "").prefix(80)),
            detailText: String((detailText ?? "").prefix(120)),
            completedSteps: completedSteps,
            totalSteps: totalSteps,
            pendingApprovals: 0
        )
        let content = ActivityContent(state: finalState, staleDate: nil)
        let dismissal: ActivityUIDismissalPolicy = .after(Date().addingTimeInterval(12))
        Task {
            await existing.end(content, dismissalPolicy: dismissal)
        }
        #endif
    }

    func endAll() {
        lastUpdateAt.removeAll()
        cleanupStaleActivities()
    }

    #if canImport(ActivityKit)
    @available(iOS 16.2, *)
    private func existingActivity(for sessionId: String) -> Activity<AntigravityActivityAttributes>? {
        Activity<AntigravityActivityAttributes>.activities.first {
            $0.attributes.sessionId == sessionId
        }
    }
    #endif
}

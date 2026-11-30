//
//  AntigravityActivityAttributes.swift
//  Antigravity for iOS — Shared ActivityKit attributes for Dynamic Island & Lock Screen Live Activities
//

#if canImport(ActivityKit)
import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct AntigravityActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// "running" | "approval" | "done" | "error"
        var phase: String
        var statusText: String
        var detailText: String
        var completedSteps: Int
        var totalSteps: Int
        var pendingApprovals: Int
    }

    var sessionId: String
    var sessionTitle: String
    var startedAt: Date
}
#endif

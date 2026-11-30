import Foundation

// The Swift client and view model are real. Replace the iOS bridge and app services in this host test.
@MainActor
final class ISHInteractiveProcess {
    static var launched: [ISHInteractiveProcess] = []
    private(set) var isRunning = false
    private(set) var sent: [[String: Any]] = []
    private(set) var executable = ""
    private(set) var arguments: [String] = []
    var acceptsWrites = true
    private var prepareOutput: (([Data], Bool) -> (() -> Void)?)?
    private var onExit: ((Int32) -> Void)?

    func start(
        withExecutable executable: String, arguments: [String], workingDirectory: String,
        environment: [String: String], prepareOutput: @escaping ([Data], Bool) -> (() -> Void)?,
        exitCallback: @escaping (Int32) -> Void
    ) -> Bool {
        self.executable = executable
        self.arguments = arguments
        self.prepareOutput = prepareOutput
        onExit = exitCallback
        isRunning = true
        Self.launched.append(self)
        return true
    }

    func write(_ data: Data) -> Bool {
        guard acceptsWrites, isRunning, data.last == 10,
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        sent.append(message)
        return true
    }

    func terminate() { isRunning = false }

    func emit(_ message: [String: Any]) throws {
        try emitBatch([message])
    }

    func emitBatch(_ messages: [[String: Any]]) throws {
        let lines = try messages.map { try JSONSerialization.data(withJSONObject: $0) }
        prepareOutput?(lines, false)?()
    }

    func exit(_ code: Int32) {
        isRunning = false
        onExit?(code)
    }
}

struct AppLogger {
    init(category: String) {}
    func info(_ message: String) {}
    func warning(_ message: String) {}
    func error(_ message: String) {}
    func debug(_ message: String) {}
}

func AppLocalized(_ key: String) -> String { key }

enum EngineTransportMode { case acp, streamJSON }

@MainActor
final class AppSettings {
    static let shared = AppSettings()
    var autoSkipPermissions = false
    let defaultWorkspace = "/root/workspace"
    var engineTransport = EngineTransportMode.acp
}

@MainActor
final class ISHKernel {
    static let shared = ISHKernel()
    let isBooted = true
}

@MainActor
final class AntigravityManager {
    static let shared = AntigravityManager()
    let isAgyBinaryPresent = true
    func ensureEnvironmentReady() async throws { await Task.yield() }
    func buildExecutionEnvironment() -> [String: String] { [:] }
}

@MainActor
final class OpenURLBroker {
    static let shared = OpenURLBroker()
    func offer(_ url: URL) {}
}

@MainActor
final class NotificationHelper {
    static let shared = NotificationHelper()
    var permissions: [String] = []
    var removedPermissions: [String] = []
    var completions: [String] = []
    func notifyPermissionNeeded(toolTitle: String, acpSessionId: String? = nil, permissionId: String? = nil) {
        permissions.append(toolTitle)
    }
    func removePermissionNotification(permissionId: String) {
        removedPermissions.append(permissionId)
    }
    func notifyTurnFinished(title: String, preview: String, sessionId: String? = nil) {
        completions.append(preview)
    }
}

@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    var activePhases: [String: String] = [:]
    func startOrUpdate(
        sessionId: String, sessionTitle: String, phase: String, statusText: String,
        detailText: String, completedSteps: Int, totalSteps: Int, pendingApprovals: Int,
        urgent: Bool = false
    ) {
        activePhases[sessionId] = phase
    }
    func end(
        sessionId: String, phase: String? = nil, statusText: String? = nil,
        detailText: String? = nil, completedSteps: Int = 0, totalSteps: Int = 0,
        immediate: Bool = false
    ) {
        activePhases.removeValue(forKey: sessionId)
    }
}

@MainActor
final class RootfsManager {
    static let shared = RootfsManager()
    func hostURL(forLinuxPath path: String) -> URL { URL(fileURLWithPath: path) }
}

@MainActor
final class ChatStore {
    static let shared = ChatStore()
    private var sessions: [String: ChatSession] = [:]
    private var transcripts: [String: [ChatMessage]] = [:]
    private(set) var transcriptSaveCount = 0
    var activeSessionIds: Set<String> = []
    var pendingApprovalSessionIds: Set<String> = []

    func createSession() -> ChatSession {
        let session = ChatSession()
        updateSession(session)
        return session
    }
    func session(for id: String) -> ChatSession? { sessions[id] }
    func updateSession(_ session: ChatSession) { sessions[session.id] = session }
    func loadMessages(for id: String) async -> [ChatMessage] { savedMessages(for: id) }
    func savedMessages(for id: String) -> [ChatMessage] { transcripts[id] ?? [] }
    func saveMessages(_ messages: [ChatMessage], for id: String) {
        transcripts[id] = messages
        transcriptSaveCount += 1
    }
}

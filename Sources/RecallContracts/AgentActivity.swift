import Foundation

package enum ConversationApp: String, Codable, CaseIterable, Sendable {
    case codex, antigravity = "agy", dsh, cursor

    package var label: String {
        switch self {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .dsh: "dsh"
        case .cursor: "Cursor"
        }
    }
}

package struct AgentConversation: Identifiable, Equatable, Sendable {
    package enum Phase: Int, CaseIterable, Codable, Sendable {
        case approval, running, completed, interrupted
        package var ended: Bool { self == .completed || self == .interrupted }
    }

    package let app: ConversationApp
    package let key: UUID
    package let title: String
    package let directory: String?
    package var phase: Phase
    package let turn: String
    package let updated: Date
    package let started: Date?
    package var projectName: String?
    package var id: String { app.rawValue + ":" + key.uuidString }
    package var event: String { turn + ":" + String(phase.rawValue) }

    package init(app: ConversationApp, key: UUID, title: String?, directory: String?,
                 phase: Phase, turn: String, updated: Date, started: Date? = nil) {
        self.app = app
        self.key = key
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160) ?? ""
        self.title = name.isEmpty ? app.label + " · " + key.uuidString.suffix(8) : String(name)
        self.directory = directory
        self.phase = phase
        self.turn = turn
        self.updated = updated
        self.started = started
    }

    package static func linked(to row: WorkspaceRecord) -> Self? {
        guard let source = row.values["conversationApp"], let app = ConversationApp(rawValue: source),
              let raw = row.values["conversationID"], let key = UUID(uuidString: raw) else { return nil }
        return Self(app: app, key: key, title: row.values["conversationTitle"] ?? row.title,
                    directory: nil, phase: .completed, turn: "", updated: .distantPast)
    }
}

package struct ConversationSnapshot: Sendable {
    package var items: [AgentConversation]
    package var unavailable: [ConversationApp]
    package init(items: [AgentConversation], unavailable: [ConversationApp] = []) {
        self.items = items
        self.unavailable = unavailable
    }
}

package protocol ConversationReading: Sendable {
    func snapshot(sources: Set<ConversationApp>, since: Date) async throws -> ConversationSnapshot
}

package extension Notification.Name {
    static let recallApprovalRequested = Notification.Name("Recall.agent.approval")
}

package protocol ConversationTaskWriting: Sendable {
    func addConversationTask(_ draft: Draft) async throws -> (record: WorkspaceRecord, created: Bool)
}

package extension Workspace {
    func conversationTask(_ conversation: AgentConversation) async throws -> (record: WorkspaceRecord, created: Bool) {
        guard let tasks = feature(.tasks), let writer = tasks.reader as? any ConversationTaskWriting
        else { throw WorkspaceError.unavailable }
        var project: UUID?
        if let directory = conversation.directory, feature(.projects) != nil {
            project = try await self.project(at: directory)?.id.key
        }
        var draft = tasks.draft(text: conversation.title, project: project)
        draft.values["conversationApp"] = conversation.app.rawValue
        draft.values["conversationID"] = conversation.key.uuidString
        draft.values["conversationTitle"] = conversation.title
        let result = try await writer.addConversationTask(draft)
        if result.created { await assistant?.recordChanged(result.record.id) }
        return result
    }
}

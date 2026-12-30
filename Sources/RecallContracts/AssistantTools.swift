import Foundation

/// Only the model adapter handles raw function calls. The UI sees validated, local actions.
package struct ModelFunction: Sendable {
    package let name: String
    package let description: String
    package let fields: Values
    package let required: [String]

    package init(_ name: String, _ description: String, fields: Values = [:], required: [String] = []) {
        self.name = name
        self.description = description
        self.fields = fields
        self.required = required
    }
}

package struct ModelCall: Sendable {
    package var id: String
    package var name: String
    package var arguments: String

    package init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

package struct ModelTurn: Sendable {
    package let text: String
    package let calls: [ModelCall]
    package let reasoning: String?

    package init(text: String, calls: [ModelCall], reasoning: String? = nil) {
        self.text = text
        self.calls = calls
        self.reasoning = reasoning
    }
}

package struct ToolExchange: Sendable {
    package let turn: ModelTurn
    package let outputs: [String]
    package var guidance: String?

    package init(turn: ModelTurn, outputs: [String], guidance: String? = nil) {
        self.turn = turn
        self.outputs = outputs
        self.guidance = guidance
    }
}

/// Bind the selected model once for an entire run, including subsequent tool turns.
package protocol ConversationModelRouting: TextGeneration {
    func conversationModel(id: String?) throws -> any ConversationModel
}

package protocol ConversationModel: TextGeneration {
    func chat(_ request: WritingRequest, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String
}

package protocol ToolCalling: ConversationModel {
    func respond(_ request: WritingRequest, functions: [ModelFunction], history: [ToolExchange],
                 onChunk: @escaping @Sendable (String) async -> Void) async throws -> ModelTurn
}

package extension ToolCalling {
    func chat(_ request: WritingRequest, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String {
        try await request.generate(using: self, onChunk: onChunk)
    }
}

public enum BotAction: Codable, Equatable, Sendable {
    case task(title: String, day: String)
    case note(title: String, body: String)
    case reminder(message: String, date: Date)
    case search(query: String)
    case disk
    case clock
    case command(name: String, argument: String)
    case inspect(scope: String, order: String, recursive: Bool, offset: Int, match: String?)
    case trash(ref: String, reason: String)
    case file(BotFileOperation, Values)
    case process(BotProcessOperation, Values)
    case plan([BotPlanStep])
    case observation(name: String, title: String)

    public var title: String {
        switch self {
        case .task: L10n.text("新建待办")
        case .note: L10n.text("新建笔记")
        case .reminder: L10n.text("安排提醒")
        case .search: L10n.text("检索工作台")
        case .disk: L10n.text("Mac 储存空间")
        case .clock: L10n.text("本地时间")
        case let .command(name, argument): argument.isEmpty ? name : "\(name) \(argument)"
        case let .inspect(scope, _, recursive, _, _): (recursive ? L10n.text("统计占用 · ") : L10n.text("列出目录 · ")) + scope
        case .trash: L10n.text("移入废纸篓")
        case .file(let operation, _): operation.title
        case let .process(operation, fields):
            if let name = fields["name"] { operation.title + " · " + name }
            else { operation.title }
        case .plan: L10n.text("更新计划")
        case .observation(_, let title): title
        }
    }
}

/// Only the summary is exposed to the model. The snapshot stays in the local run.
package struct BotFile: Codable, Equatable, Identifiable, Sendable {
    package let id: String
    package let url: URL
    package let kind: String
    package let bytes: Int64
    package let modified: Date
    package let folder: Bool
    package let complete: Bool
    package let stamp: String?
    package let observed: Date

    package init(url: URL, kind: String, bytes: Int64, modified: Date, folder: Bool,
                 complete: Bool, stamp: String?) {
        self.id = "F" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
        self.url = url
        self.kind = kind
        self.bytes = bytes
        self.modified = modified
        self.folder = folder
        self.complete = complete
        self.stamp = stamp
        self.observed = .now
    }

    package var summary: String {
        "\(id) \(kind) \(bytes)B \(modified.ISO8601Format()) \(complete ? "" : L10n.text("部分统计 "))"
            + (stamp == nil ? "只读" : "可提案")
    }
}

public struct BotTool: Codable, Equatable, Identifiable, Sendable {
    public struct Match: Codable, Equatable, Identifiable, Sendable {
        public let id: RecordID
        public let title: String
        package init(id: RecordID, title: String) {
            self.id = id
            self.title = title
        }
    }

    public enum State: String, Codable, Sendable {
        case pending, completed, declined, failed
    }

    public let id: UUID
    public package(set) var action: BotAction
    public package(set) var state = State.pending
    public package(set) var receipt = ""
    public package(set) var record: RecordID?
    public package(set) var matches = [Match]()
    package var files: [BotFile]?
    package var change: BotFileChange?
    package var directoryIdentity: String?
    package var started: Date?
    package var duration: Double?

    package init(_ action: BotAction, id: UUID = UUID()) {
        self.id = id
        self.action = action
    }
}

extension BotRun {
    // Earlier storage reviews had no call ID. Reuse their run ID until the first decision.
    package var toolCards: [BotTool] {
        if let tools { return tools }
        if steps == [.storage], status == .question { return [BotTool(.disk, id: id)] }
        return []
    }
}

import Foundation

/// Only these values cross the model boundary. Local record identifiers stay in the host.
public struct CollaborationSource: Identifiable, Sendable {
    public let id: RecordID
    public let title: String
    public let text: String

    public init(id: RecordID, title: String, text: String) {
        self.id = id
        self.title = title
        self.text = text
    }
}

/// Tools return host-rendered results. Creating a draft never writes a record.
public enum CollaborationResult: Sendable {
    case sources([CollaborationSource])
    case draft(Draft)
    case text(String)
}

public struct CollaborationTool: Sendable {
    public enum Kind: Sendable, Equatable {
        case lookup, draft(FeatureID), action
    }

    public let name: String
    public let title: String
    public let kind: Kind
    public let description: String
    public let arguments: Values
    public let required: Set<String>
    private let perform: @Sendable (Values) async throws -> CollaborationResult

    public init(name: String, description: String, arguments: Values, required: Set<String> = [],
                title: String? = nil, kind: Kind = .action,
                perform: @escaping @Sendable (Values) async throws -> CollaborationResult) {
        self.name = name
        self.title = title ?? description
        self.kind = kind
        self.description = description
        self.arguments = arguments
        self.required = required
        self.perform = perform
    }

    public func accepts(_ input: Values) -> Bool {
        input.keys.allSatisfy { arguments[$0] != nil } && required.allSatisfy {
            guard let value = input[$0] else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public func call(_ input: Values) async throws -> CollaborationResult {
        try Task.checkCancellation()
        guard accepts(input) else { throw WorkspaceError.invalid(L10n.text("动作参数不完整或超出允许范围。")) }
        let result = try await perform(input)
        try Task.checkCancellation()
        return result
    }
}

// Stored turns from earlier versions are decoded when rebuilding the local search index.
public struct EvidenceReference: Codable, Sendable, Identifiable {
    public let id: RecordID
    public let title: String
}

public struct AgentContribution: Codable, Sendable {
    public let role: String
    public let task: String
    public let result: String
    public let failed: Bool
}

public struct CollaborationSuggestion: Codable, Sendable {
    public let label: String
    public let tool: String?
    public let arguments: Values?
}

public struct CollaborationTurn: Codable, Sendable, Identifiable {
    public let id: UUID
    public let question: String
    public let answer: String
    public let suggestions: [CollaborationSuggestion]
    public let references: [EvidenceReference]
    public let contributions: [AgentContribution]
    public let destinations: [Int: RecordID]
    public let saved: [Int: String]
}

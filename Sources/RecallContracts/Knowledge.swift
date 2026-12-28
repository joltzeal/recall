import Foundation

/// An immutable field allowlist. Does not retain readers, writers or the database.
package struct KnowledgeProjection: Sendable {
    let feature: FeatureID
    let label: String
    let fields: [Field]
    let output: String
    let outputLabel: String

    package func embeddingText(for row: WorkspaceRecord) -> String {
        var parts = [row.title]
        for field in fields {
            switch field.kind {
            case .text, .multiline, .copyable, .tags:
                if let value = row.values[field.id], !value.isEmpty, value != row.title { parts.append(value) }
            default: continue
            }
        }
        if let summary = row.values[output], !summary.isEmpty { parts.append(summary) }
        return parts.joined(separator: "\n")
    }

    package func source(for row: WorkspaceRecord) -> CollaborationSource? {
        guard row.id.feature == feature else { return nil }
        var lines = [label + " · " + row.title]
        for field in fields {
            if let value = row.values[field.id], !value.isEmpty, value != row.title {
                lines.append(field.label + "\n" + value)
            }
        }
        if let value = row.values[output], !value.isEmpty {
            lines.append(outputLabel + "\n" + value)
        }
        return CollaborationSource(id: row.id, title: row.title, text: lines.joined(separator: "\n"))
    }
}

public protocol LocalEmbedding: Sendable {
    var version: String { get }
    func vector(for text: String) async throws -> [Float]?
}

public protocol KnowledgeAdapter: Sendable {
    var extensions: Set<String> { get }
    func preview(_ url: URL) async throws -> KnowledgeItem
}

public struct KnowledgeItem: Identifiable, Sendable {
    public static let feature: FeatureID = "knowledge"
    public enum Kind: String, Sendable {
        case memory, attachment
    }

    public let id: UUID
    public let kind: Kind
    public let revision: Int
    public let origin: RecordID?
    public let updated: Date
    public var project: UUID?
    public var title: String
    public var text: String

    public init(id: UUID = UUID(), kind: Kind, revision: Int = 0, origin: RecordID? = nil,
                updated: Date = Date(), project: UUID? = nil, title: String, text: String) {
        self.id = id
        self.kind = kind
        self.revision = revision
        self.origin = origin
        self.updated = updated
        self.project = project
        self.title = title
        self.text = text
    }

    public var source: CollaborationSource {
        CollaborationSource(id: RecordID(Self.feature, key: id), title: title,
                            text: (kind == .memory ? "记忆" : "外部资料") + " · " + title + "\n" + text)
    }
}

public struct KnowledgeLink: Sendable, Identifiable {
    public enum Relation: String, Sendable {
        case project = "项目归属"
        case source = "整理来源"
        case manual = "手动关联"
        case origin = "记忆来源"
    }

    public let source: CollaborationSource
    public let relation: Relation
    public let incoming: Bool
    public var id: RecordID { source.id }

    public init(source: CollaborationSource, relation: Relation, incoming: Bool) {
        self.source = source
        self.relation = relation
        self.incoming = incoming
    }
}

public protocol KnowledgeEngine: Sendable {
    var indexed: Set<FeatureID> { get }
    var adapters: [any KnowledgeAdapter] { get }
    var supportsEmbedding: Bool { get }
    func prepare() async throws
    func search(_ query: String, project: UUID?, excluding: RecordID?, semantic: Bool,
                limit: Int) async throws -> [CollaborationSource]
    func searchItems(_ query: String, project: UUID?, limit: Int) async throws -> [CollaborationSource]
    func source(for id: RecordID, project: UUID?) async throws -> CollaborationSource?
    func links(to id: RecordID, project: UUID?) async throws -> [KnowledgeLink]
    func items(project: UUID?) async throws -> [KnowledgeItem]
    func save(_ item: KnowledgeItem) async throws -> KnowledgeItem
    func remove(_ item: KnowledgeItem) async throws
}

public extension KnowledgeEngine {
    func searchItems(_ query: String, project: UUID?, limit: Int) async throws -> [CollaborationSource] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard limit > 0, !terms.isEmpty else { return [] }
        let available = try await items(project: project)
        return Array(available.lazy.map(\.source).filter { source in
            terms.contains(where: source.text.localizedStandardContains)
        }.prefix(limit))
    }
}

public struct AgentSession: Sendable {
    public let revision: Int
    public var turns: [CollaborationTurn]

    public init(revision: Int = 0, turns: [CollaborationTurn] = []) {
        self.revision = revision
        self.turns = turns
    }
}

public protocol SessionArchive: Sendable {
    func matching(_ terms: [String]) async throws -> [RecordID]
    func load(for scope: RecordID?) async throws -> AgentSession
    func save(_ session: AgentSession, for scope: RecordID?) async throws -> AgentSession
}

public extension SessionArchive {
    func matching(_ terms: [String]) async throws -> [RecordID] { [] }
}

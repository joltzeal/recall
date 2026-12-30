import Foundation

package struct FilingOptions: Codable, Equatable, Sendable {
    package enum Strength: String, Codable, CaseIterable, Sendable {
        case careful, standard, broad
        var threshold: Double {
            switch self {
            case .careful: 0.93
            case .standard: 0.85
            case .broad: 0.78
            }
        }
    }
    // An existing smart-folder preference authorized virtual groups, never physical moves.
    package var automatic = false
    package var create = true
    package var append = true
    package var images = false
    package var minimum = 3
    package var strength = Strength.standard
    package init() {}
}

package struct FilingFolder: Codable, Equatable, Sendable {
    package let id: UUID
    package var detail: String
    package var generated: Bool
    package var locked = false
    package var preferred = Set<UUID>()
    package var excluded = Set<UUID>()
    package init(generated: Bool = false, detail: String = "") {
        id = UUID()
        self.generated = generated
        self.detail = detail
    }
}

package struct FilingState: Codable, Sendable {
    package var version: UUID?
    package var folders = [String: FilingFolder]()
    package var held = Set<UUID>()
    package var dismissed = Set<String>()
    package init() {}

    package func locked(_ path: String) -> Bool {
        folders.contains { $0.value.locked && (path == $0.key || path.hasPrefix($0.key + "/")) }
    }
}

package struct FilingCache: Sendable {
    package let id: UUID
    package let revision: Int
    package let model: String
    package let summary: String
    package let vector: [Float]

    package init(id: UUID, revision: Int, model: String, summary: String, vector: [Float]) {
        self.id = id
        self.revision = revision
        self.model = model
        self.summary = summary
        self.vector = vector
    }
}

package struct FilingRun: Identifiable, Sendable, Codable {
    package struct Change: Codable, Sendable {
        package let id: UUID
        package let revision: Int
        package let before: String?
        package let after: String?
        package let stack: Values?
        package init(_ row: WorkspaceRecord, to path: String?, split: Bool) {
            id = row.id.key
            revision = row.revision + 1
            before = row.values["collectionFolder"]
            after = path
            stack = split ? row.values.filter { ["stackID", "stackName", "stackOrder"].contains($0.key) } : nil
        }
    }

    package let id: UUID
    package let date: Date
    package let kind: Kind
    package let changes: [Change]
    package var undone = false
    package enum Kind: String, Codable, Sendable { case automatic, review, merge, dissolve }
    package init(_ kind: Kind, changes: [Change]) {
        id = UUID()
        date = Date()
        self.kind = kind
        self.changes = changes
    }
}

package struct FilingMove: Sendable {
    package let row: WorkspaceRecord
    package let destination: String?
    package var detail = ""
    package var split = false
    package init(row: WorkspaceRecord, destination: String?, detail: String = "", split: Bool = false) {
        self.row = row
        self.destination = destination
        self.detail = detail
        self.split = split
    }
}

package protocol FilingStoring: SmartFolderStoring {
    func filingState() async throws -> FilingState
    func filingHistory() async throws -> [FilingRun]
    func filingCache() async throws -> [UUID: FilingCache]
    func cacheFiling(_ entries: [FilingCache]) async throws
    func editFolder(_ path: String, locked: Bool, detail: String, version: UUID?) async throws
    func commitFiling(_ moves: [FilingMove], kind: FilingRun.Kind, version: UUID?, source: String?) async throws
    func undoFiling(_ id: UUID) async throws
}

package protocol SemanticFolderJudging: FolderDecisionServing {
    func membership(topic: String, examples: [String], summaries: [String]) async throws -> [Double]
}

package protocol FilingVision: Sendable {
    func describe(preview: Data, request: WritingRequest) async throws -> String
}

package struct FilingSuggestion: Identifiable, Sendable {
    package struct Item: Identifiable, Sendable {
        package var id: RecordID { rows[0].id }
        package let rows: [WorkspaceRecord]
        package let score: Double
        package let review: Bool
        package let split: Bool
        package var selected: Bool
    }
    package let id = UUID()
    package var name: String
    package let detail: String
    package var items: [Item]
    package var selectedCount: Int { items.count(where: \.selected) }
}

package struct FilingPlan: Sendable {
    package var groups = [FilingSuggestion]()
    var queuedRevisions = [UUID: Int]()
    package var missing = 0
    package var unavailableImages = 0
    package var skippedStacks = 0
    package var version: UUID?
    package var selectedCount: Int { groups.reduce(0) { $0 + $1.selectedCount } }
    package var moves: [FilingMove] {
        groups.flatMap { group in
            let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return group.items.filter(\.selected).flatMap { item in
                item.rows.map { FilingMove(row: $0, destination: name, detail: group.detail, split: item.split) }
            }
        }
    }
    package init() {}
}

package struct FilingProgress: Sendable, Equatable {
    package enum Phase: Sendable { case content, grouping, reviewing }
    package let phase: Phase
    package let done: Int
    package let total: Int
    package init(phase: Phase, done: Int, total: Int) {
        self.phase = phase
        self.done = done
        self.total = total
    }
}

package extension WorkspaceRecord {
    var filingPath: String { values["collectionFolder"] ?? "" }
}

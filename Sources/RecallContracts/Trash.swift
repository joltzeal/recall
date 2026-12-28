import Foundation

public struct TrashEntry: Identifiable, Sendable, Equatable {
    public let id: RecordID
    public let revision: Int
    public let title: String
    public let deletedAt: Date

    public init(id: RecordID, revision: Int, title: String, deletedAt: Date) {
        self.id = id
        self.revision = revision
        self.title = title
        self.deletedAt = deletedAt
    }
}

/// Each batch belongs to one writer and commits as a unit.
public protocol RecordTrash: Sendable {
    func entries() async throws -> [TrashEntry]
    func move(_ records: [WorkspaceRecord]) async throws -> [TrashEntry]
    func restore(_ entries: [TrashEntry]) async throws -> [WorkspaceRecord]
}

public extension Workspace {
    func trashContents() async throws -> [TrashEntry] {
        var entries = [TrashEntry]()
        for owner in features {
            if let trash = owner.writer?.trash {
                entries += try await trash.entries()
            }
        }
        return entries.sorted { $0.deletedAt > $1.deletedAt }
    }

    @discardableResult
    func moveToTrash(_ records: [WorkspaceRecord]) async throws -> [TrashEntry] {
        guard let first = records.first, let trash = self[first.id.feature]?.writer?.trash,
              records.allSatisfy({ $0.id.feature == first.id.feature }) else { throw WorkspaceError.unavailable }
        let moved = try await trash.move(records)
        for row in records where row.webResource != nil { await reading.remove(row.id) }
        return moved
    }

    @discardableResult
    func restoreFromTrash(_ entries: [TrashEntry]) async throws -> [WorkspaceRecord] {
        guard let first = entries.first, let trash = self[first.id.feature]?.writer?.trash,
              entries.allSatisfy({ $0.id.feature == first.id.feature }) else { throw WorkspaceError.unavailable }
        let restored = try await trash.restore(entries)
        for record in restored where record.needsWebWork {
            await reading.add(record, workspace: self)
        }
        return restored
    }
}

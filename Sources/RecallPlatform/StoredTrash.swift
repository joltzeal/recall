import Foundation
import GRDB
import RecallContracts

/// Only built-in stores supply table and column identifiers. Trash lists omit document payloads.
package struct StoredTrash: RecordTrash {
    package enum Table: Sendable {
        case projects
        case documents(CollectionName)

        var name: String {
            switch self {
            case .projects: "projects"
            case .documents(let collection): collection.rawValue
            }
        }

        var title: String {
            switch self {
            case .projects: "name"
            case .documents: "title"
            }
        }

        package func migrate(_ db: Database) throws {
            try db.execute(sql: """
                ALTER TABLE \(name) ADD COLUMN deletedAt REAL;
                CREATE INDEX \(name)_trash ON \(name)(deletedAt DESC) WHERE deletedAt IS NOT NULL;
                """)
        }
    }

    private let table: Table
    private let storage: Storage
    private let decode: @Sendable (Row) throws -> WorkspaceRecord

    private let validateRestore: @Sendable (Database, WorkspaceRecord) throws -> Void

    package init(_ table: Table, storage: Storage, decode: @escaping @Sendable (Row) throws -> WorkspaceRecord,
                 validateRestore: @escaping @Sendable (Database, WorkspaceRecord) throws -> Void = { _, _ in }) {
        self.validateRestore = validateRestore
        self.table = table
        self.storage = storage
        self.decode = decode
    }

    private func entry(_ row: Row) throws -> TrashEntry {
        guard let key = UUID(uuidString: row["id"]) else { throw WorkspaceError.invalid(L10n.text("无法读取记录标识。")) }
        return TrashEntry(id: RecordID(FeatureID(table.name), key: key), revision: row["revision"],
                          title: row[table.title], deletedAt: Date(timeIntervalSince1970: row["deletedAt"]))
    }

    package func entries() async throws -> [TrashEntry] {
        try await storage.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, revision, \(table.title), deletedAt FROM \(table.name) WHERE deletedAt IS NOT NULL
                ORDER BY deletedAt DESC, id
                """).map(entry)
        }
    }

    package func move(_ records: [WorkspaceRecord]) async throws -> [TrashEntry] {
        try await storage.write { db in
            let now = Date().timeIntervalSince1970
            return try records.map { record in
                try Task.checkCancellation()
                guard record.id.feature.value == table.name else { throw WorkspaceError.unavailable }
                guard let row = try Row.fetchOne(db, sql: """
                    UPDATE \(table.name) SET revision = revision + 1, deletedAt = ?
                    WHERE id = ? AND revision = ? AND deletedAt IS NULL
                    RETURNING id, revision, \(table.title), deletedAt
                    """, arguments: [now, record.id.key.uuidString, record.revision]) else {
                    throw WorkspaceError.conflict
                }
                try storage.index.remove(db, record.id)
                return try entry(row)
            }
        }
    }

    package func restore(_ entries: [TrashEntry]) async throws -> [WorkspaceRecord] {
        try await storage.write { db in
            try entries.map { item in
                try Task.checkCancellation()
                guard item.id.feature.value == table.name else { throw WorkspaceError.unavailable }
                guard let row = try Row.fetchOne(db, sql: """
                    UPDATE \(table.name) SET revision = revision + 1, deletedAt = NULL
                    WHERE id = ? AND revision = ? AND deletedAt IS NOT NULL RETURNING *
                    """, arguments: [item.id.key.uuidString, item.revision]) else {
                    throw WorkspaceError.conflict
                }
                let record = try decode(row)
                try validateRestore(db, record)
                if case .documents(.bookmarks) = table, record.values["url"] != nil,
                   try CollectionName.duplicate(db, identity: CapturedLink.identity(record.subtitle),
                                                excluding: item.id.key.uuidString) != nil {
                    throw WorkspaceError.invalid(L10n.text("已有相同网址的收藏。请先移走现有收藏，再恢复这一条。"))
                }
                try storage.index.update(db, record)
                return record
            }
        }
    }
}

import Foundation
import GRDB
import RecallContracts

/// Only internal, statically declared collections may supply SQL identifiers.
public enum CollectionName: String, Sendable, IndexedStore {
    case tasks, notes, bookmarks

    public var id: FeatureID { FeatureID(rawValue) }

    package func enumerate(_ db: Database, visit: (WorkspaceRecord) throws -> Void) throws {
        try enumerate(db, query: "", visit: visit)
    }

    fileprivate func enumerate(_ db: Database, query: String, visit: (WorkspaceRecord) throws -> Void) throws {
        var sql = "SELECT * FROM \(rawValue) WHERE deletedAt IS NULL"
        var arguments = StatementArguments()
        if !query.isEmpty, try KnowledgeIndex.ready(db, id) {
            sql += """
                 AND id IN (
                    SELECT d.key FROM knowledge_search JOIN knowledge_documents d ON d.rowid = knowledge_search.rowid
                    WHERE knowledge_search MATCH ? AND d.feature = ?
                )
                """
            arguments = [KnowledgeIndex.phrase(query), rawValue]
        }
        let rows = try Row.fetchCursor(db, sql: sql + " ORDER BY updated DESC, id", arguments: arguments)
        while let row = try rows.next() {
            try Task.checkCancellation()
            let record = try decode(row)
            guard query.isEmpty || record.title.localizedStandardContains(query)
                    || record.values.values.contains(where: { $0.localizedStandardContains(query) }) else { continue }
            try visit(record)
        }
    }

    fileprivate func decode(_ row: Row) throws -> WorkspaceRecord {
        guard let key = UUID(uuidString: row["id"]) else { throw WorkspaceError.invalid(L10n.text("无法读取记录标识。")) }
        var values = try JSONDecoder().decode(Values.self, from: row["payload"])
        if self == .bookmarks { RepositoryContent.adaptLegacySource(&values) }
        return WorkspaceRecord(id: RecordID(id, key: key), revision: row["revision"],
                               title: row["title"], subtitle: row["summary"],
                               values: values,
                               updated: Date(timeIntervalSince1970: row["updated"]))
    }

    private var openPredicate: String {
        self == .tasks ? "json_extract(CAST(payload AS TEXT), '$.done') IS NOT '1'" : "1"
    }

    fileprivate func predicate(unassigned: Bool) -> String {
        if !unassigned { return openPredicate }
        let links = self == .bookmarks ? " AND coalesce(json_extract(CAST(payload AS TEXT), '$.resourceLinks'), '') = ''" : ""
        return openPredicate + links + " AND coalesce(json_extract(CAST(payload AS TEXT), '$.projectID'), '') = ''"
    }

    public var migrations: [Migration] { migrations(including: []) }

    package func migrations(including additional: [Migration]) -> [Migration] {
        [migration, Migration(rawValue + ".002") { db in
            // Partial indexes keep sidebar counts independent of note body size.
            try db.execute(sql: """
                CREATE INDEX \(rawValue)_inbox ON \(rawValue)(id) WHERE \(predicate(unassigned: true))
                """)
            if self == .tasks {
                try db.execute(sql: "CREATE INDEX tasks_open ON tasks(id) WHERE \(openPredicate)")
            }
        }] + (self == .bookmarks ? [Self.bookmarkIdentity] : []) + additional + [trashMigration]
    }

    private var trashMigration: Migration {
        Migration(rawValue + (self == .tasks ? ".003" : ".004")) { db in
            try StoredTrash.Table.documents(self).migrate(db)
            try db.execute(sql: """
                DROP INDEX \(rawValue)_inbox;
                CREATE INDEX \(rawValue)_inbox ON \(rawValue)(id)
                    WHERE deletedAt IS NULL AND \(predicate(unassigned: true));
                """)
            if self == .tasks {
                try db.execute(sql: """
                    DROP INDEX tasks_open;
                    CREATE INDEX tasks_open ON tasks(id) WHERE deletedAt IS NULL AND \(openPredicate);
                    """)
            }
        }
    }

    static func duplicate(_ db: Database, identity: String, excluding id: String) throws -> WorkspaceRecord? {
        try Row.fetchOne(db, sql: """
            SELECT * FROM bookmarks WHERE identity = ? AND id != ? AND deletedAt IS NULL
            ORDER BY updated DESC, id LIMIT 1
            """, arguments: [identity, id]).map(CollectionName.bookmarks.decode)
    }

    // Existing duplicates keep their own IDs and backlinks. Future writes check under the write lock.
    private static let bookmarkIdentity = Migration("bookmarks.003") { db in
        try db.execute(sql: "ALTER TABLE bookmarks ADD COLUMN identity TEXT")
        let rows = try Row.fetchAll(db, sql: "SELECT id, summary, title FROM bookmarks")
        for row in rows {
            let address: String = row["summary"]
            let title: String = row["title"]
            var fallback = title
            if let url = URL(string: address), title == url.host, let name = CapturedLink.repository(url) {
                fallback = name
            }
            try db.execute(sql: """
                UPDATE bookmarks SET identity = ?,
                    title = CASE WHEN trim(coalesce(json_extract(CAST(payload AS TEXT), '$.title'), '')) = ''
                        THEN ? ELSE title END WHERE id = ?
                """, arguments: [CapturedLink.identity(address), fallback, row["id"] as String])
        }
        try db.execute(sql: "CREATE INDEX bookmarks_identity ON bookmarks(identity)")
        try db.execute(sql: """
            CREATE INDEX bookmarks_pending ON bookmarks(updated)
            WHERE json_extract(CAST(payload AS TEXT),'$.fetchPending') IS NOT NULL
            """)
    }

    private var migration: Migration {
        Migration(rawValue + ".001") { db in
            try db.execute(sql: """
                CREATE TABLE \(rawValue) (
                    id TEXT PRIMARY KEY NOT NULL,
                    revision INTEGER NOT NULL CHECK (revision > 0),
                    title TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    updated REAL NOT NULL
                );
                CREATE INDEX \(rawValue)_order ON \(rawValue)(updated DESC, id);
                """)
        }
    }
}

public protocol InboxCounting: RecordReader {
    func inboxCount() async throws -> Int
}

/// Let the owner commit a record and a caller's receipt under the same write lock.
package protocol TransactionalRecordWriter: RecordWriter {
    func save(_ draft: Draft, inTransaction: @escaping @Sendable (Database, WorkspaceRecord) throws -> Void) async throws -> WorkspaceRecord
}

public struct DocumentStore: InboxCounting, TransactionalRecordWriter, RecordBatchReading, PendingSourceReading {
    public typealias Normalize = @Sendable (inout Values) throws -> (title: String, summary: String)
    private let collection: CollectionName
    private let storage: Storage
    private let normalize: Normalize

    public var trash: (any RecordTrash)? {
        StoredTrash(.documents(collection), storage: storage, decode: collection.decode)
    }

    public init(_ collection: CollectionName, storage: Storage, normalize: @escaping Normalize) {
        self.collection = collection
        self.storage = storage
        self.normalize = normalize
    }

    public func list(query: String) async throws -> [WorkspaceRecord] {
        try await storage.read { db in
            var result = [WorkspaceRecord]()
            try collection.enumerate(db, query: query) { result.append($0) }
            return result
        }
    }

    public func records(keys: Set<UUID>) async throws -> [WorkspaceRecord] {
        guard !keys.isEmpty else { return [] }
        return try await storage.read { db in
            let slots = Array(repeating: "?", count: keys.count).joined(separator: ",")
            return try Row.fetchAll(db, sql: "SELECT * FROM \(collection.rawValue) WHERE deletedAt IS NULL AND id IN (\(slots))",
                                    arguments: StatementArguments(keys.map(\.uuidString))).map(collection.decode)
        }
    }

    public func pendingSources() async throws -> [WorkspaceRecord] {
        guard collection == .bookmarks else { return [] }
        return try await storage.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM bookmarks WHERE deletedAt IS NULL AND
                  (json_extract(CAST(payload AS TEXT),'$.fetchPending') IS NOT NULL OR
                   json_extract(CAST(payload AS TEXT),'$.webJob') IS NOT NULL)
                ORDER BY updated DESC
                """).map(collection.decode)
        }
    }

    public func inboxCount() async throws -> Int {
        try await count(unassigned: true)
    }

    public func count(unassigned: Bool = false) async throws -> Int {
        try await storage.read { db in
            let sql = "SELECT count(*) FROM \(collection.rawValue) WHERE deletedAt IS NULL AND \(collection.predicate(unassigned: unassigned))"
            return try Int.fetchOne(db, sql: sql) ?? 0
        }
    }

    public func save(_ draft: Draft) async throws -> WorkspaceRecord {
        try await save(draft) { _, _ in }
    }

    public func save(_ draft: Draft, inTransaction: @escaping @Sendable (Database, WorkspaceRecord) throws -> Void) async throws -> WorkspaceRecord {
        try await save(draft, beforeWrite: { _ in }, inTransaction: inTransaction)
    }

    package func save(_ draft: Draft, beforeWrite: @escaping @Sendable (Database) throws -> Void,
                      inTransaction: @escaping @Sendable (Database, WorkspaceRecord) throws -> Void) async throws -> WorkspaceRecord {
        try await storage.write { db in
            try write(draft, db: db, beforeWrite: beforeWrite, inTransaction: inTransaction)
        }
    }

    package func organize(_ drafts: [Draft], allowedKeys: Set<String>,
                          beforeWrite: @escaping @Sendable (Database) throws -> Void = { _ in }) async throws -> [WorkspaceRecord] {
        guard Set(drafts.map(\.id)).count == drafts.count else { throw WorkspaceError.conflict }
        return try await storage.write { db in
            try Task.checkCancellation()
            try beforeWrite(db)
            return try drafts.map { draft in
                try Task.checkCancellation()
                guard draft.expectedRevision != nil, draft.original == nil, draft.preview == nil,
                      let row = try Row.fetchOne(db, sql: "SELECT * FROM \(collection.rawValue) WHERE id = ?",
                                                 arguments: [draft.id.key.uuidString]) else { throw WorkspaceError.conflict }
                let previous = try collection.decode(row)
                guard previous.revision == draft.expectedRevision else { throw WorkspaceError.conflict }
                let changed = Set(previous.values.keys).union(draft.values.keys).filter { previous.values[$0] != draft.values[$0] }
                guard changed.isSubset(of: allowedKeys) else { throw WorkspaceError.invalid(L10n.text("批量整理仅支持修改分类属性。")) }
                return try write(draft, db: db, beforeWrite: { _ in }, inTransaction: { _, _ in })
            }
        }
    }

    package func saveInTransaction(_ draft: Draft, db: Database) throws -> WorkspaceRecord {
        try write(draft, db: db, beforeWrite: { _ in }, inTransaction: { _, _ in })
    }

    private func write(_ draft: Draft, db: Database, beforeWrite: (Database) throws -> Void,
                       inTransaction: (Database, WorkspaceRecord) throws -> Void) throws -> WorkspaceRecord {
        guard draft.id.feature == collection.id else { throw WorkspaceError.unavailable }
        var fields = draft.values
        if let project = fields["projectID"], !project.isEmpty, UUID(uuidString: project) == nil {
            throw WorkspaceError.invalid(L10n.text("请选择有效项目。"))
        }
        let text = try normalize(&fields)
        let values = fields
        let id = draft.id.key.uuidString
        let table = collection.rawValue
        let previous = try Row.fetchOne(db, sql: "SELECT * FROM \(table) WHERE id = ?", arguments: [id])
        let old: Int? = previous?["revision"]
        let deletedAt: Double? = previous?["deletedAt"]
        guard deletedAt == nil, old == draft.expectedRevision else { throw WorkspaceError.conflict }
        try beforeWrite(db)
        var payload = values
        if let previous, payload["insight"] != nil {
            let prior = try collection.decode(previous).values
            if collection == .notes, payload["insightScope"] == "body" {
                let source = draft.noteInsightBody ?? prior["body"]
                if source != payload["body"] {
                    Enrichment.invalidateInsight(&payload)
                }
            } else if collection == .bookmarks, payload["insightScope"] == "fileContent" {
                if ["body", "assetText", "visualTags"].contains(where: { prior[$0] != payload[$0] }) {
                    Enrichment.invalidateInsight(&payload)
                }
            } else if collection == .bookmarks, payload["webCategory"] != nil {
                if prior["url"] != payload["url"] || prior["sourceText"] != payload["sourceText"] {
                    Enrichment.invalidateInsight(&payload)
                }
            } else if ["url", "thought", "title", "body", "tags", "imageID", "summary", "sourceText"].contains(where: {
                prior[$0] != payload[$0]
            }) { Enrichment.invalidateInsight(&payload) }
        }
        var identity: String?
        if collection == .bookmarks, let previous {
            let prior = try collection.decode(previous).values
            guard (prior["url"] == nil) == (payload["url"] == nil),
                  prior["url"] != nil || prior["collectionKind"] == payload["collectionKind"] else {
                throw WorkspaceError.invalid(L10n.text("请新建收藏以更换类型。"))
            }
        }
        if collection == .bookmarks, payload["url"] != nil {
            let key = CapturedLink.identity(text.summary)
            let original: String? = previous?["identity"]
            if key != original, let match = try CollectionName.duplicate(db, identity: key, excluding: id) {
                throw DuplicateBookmark(existing: match)
            }
            identity = key
        }
        let bytes = try JSONEncoder().encode(payload)
        let revision = (old ?? 0) + 1
        let now: Date
        if draft.preservesUpdateDate, let timestamp: Double = previous?["updated"] {
            now = Date(timeIntervalSince1970: timestamp)
        } else {
            now = Date()
        }
        try db.execute(sql: """
            INSERT INTO \(table)(id, revision, title, summary, payload, updated)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET revision=excluded.revision, title=excluded.title,
                summary=excluded.summary, payload=excluded.payload, updated=excluded.updated
            """, arguments: [id, revision, text.title, text.summary, bytes, now.timeIntervalSince1970])
        if let identity, previous?["identity"] as String? != identity {
            try db.execute(sql: "UPDATE bookmarks SET identity = ? WHERE id = ?", arguments: [identity, id])
        }
        let saved = WorkspaceRecord(id: draft.id, revision: revision, title: text.title,
                               subtitle: text.summary, values: payload,
                               updated: Date(timeIntervalSince1970: now.timeIntervalSince1970))
        try storage.index.update(db, saved)
        try inTransaction(db, saved)
        return saved
    }
}

public struct Aggregate: RecordReader {
    private let sources: [any RecordReader]
    private let filter: @Sendable ([WorkspaceRecord]) -> [WorkspaceRecord]

    public init(_ services: Services, sources: [FeatureID],
                filter: @escaping @Sendable ([WorkspaceRecord]) -> [WorkspaceRecord] = { $0 }) throws {
        self.sources = try sources.map { id in
            guard let reader = services.readers[id] else { throw WorkspaceError.invalidRegistration(id.value) }
            return reader
        }
        self.filter = filter
    }

    public func list(query: String) async throws -> [WorkspaceRecord] {
        var rows = [WorkspaceRecord]()
        for reader in sources {
            try Task.checkCancellation()
            rows += try await reader.list(query: query)
        }
        return filter(rows)
    }
}

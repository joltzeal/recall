import Foundation
import GRDB
import RecallContracts

/// A store supplies its own cursor for upgrades. No knowledge query reads another module's tables.
package protocol IndexedStore: Sendable {
    func enumerate(_ db: Database, visit: (WorkspaceRecord) throws -> Void) throws
}

package final class KnowledgeIndex: @unchecked Sendable {
    // Frozen by composition before exposing the workspace. Direct store clients can omit registration.
    private let lock = NSLock()
    private var projections = [FeatureID: KnowledgeProjection]()
    private var projectID: FeatureID?
    private var noteID: FeatureID?

    func register(_ features: [Feature]) {
        lock.withLock {
            for feature in features {
                projections[feature.id] = feature.projection
                if feature.layout == .projects { projectID = feature.id }
                if feature.layout == .notes { noteID = feature.id }
            }
        }
    }

    static let migration = Migration("knowledge.001") { db in
        try db.execute(sql: """
            CREATE TABLE knowledge_ready(feature TEXT PRIMARY KEY);
            CREATE TABLE knowledge_documents(
                rowid INTEGER PRIMARY KEY AUTOINCREMENT, feature TEXT NOT NULL, key TEXT NOT NULL,
                revision INTEGER NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL, updated REAL NOT NULL,
                scope TEXT, sample TEXT NOT NULL, UNIQUE(feature, key)
            );
            CREATE INDEX knowledge_recent ON knowledge_documents(updated DESC);
            CREATE VIRTUAL TABLE knowledge_search USING fts5(shared, local, tokenize='ascii');
            CREATE TABLE knowledge_edges(
                owner INTEGER NOT NULL REFERENCES knowledge_documents(rowid) ON DELETE CASCADE,
                feature TEXT NOT NULL, key TEXT NOT NULL, relation TEXT NOT NULL,
                PRIMARY KEY(owner, feature, key, relation)
            );
            CREATE INDEX knowledge_reverse ON knowledge_edges(feature, key);
            CREATE TABLE knowledge_vectors(
                document INTEGER PRIMARY KEY REFERENCES knowledge_documents(rowid) ON DELETE CASCADE,
                model TEXT NOT NULL, vector BLOB NOT NULL
            );
            CREATE TABLE knowledge_items(
                id TEXT PRIMARY KEY, kind TEXT NOT NULL, revision INTEGER NOT NULL,
                title TEXT NOT NULL, body TEXT NOT NULL, project TEXT, origin BLOB, updated REAL NOT NULL
            );
            """)
    }

    // One token per folded scalar preserves phrase positions for Chinese, single characters and URLs.
    static func tokens(_ text: String) -> String {
        let normalized = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                                      locale: Locale(identifier: "en_US_POSIX"))
        var result = ""
        result.reserveCapacity(normalized.utf8.count * 2)
        for scalar in normalized.unicodeScalars {
            result.append(String(scalar.value, radix: 16))
            result.append(" ")
        }
        return result
    }

    static func phrase(_ text: String) -> String {
        "\"" + tokens(text) + "\""
    }

    static func ready(_ db: Database, _ id: FeatureID) throws -> Bool {
        try String.fetchOne(db, sql: "SELECT feature FROM knowledge_ready WHERE feature = ?",
                            arguments: [id.value]) != nil
    }

    func prepare(_ db: Database, stores: [FeatureID: any IndexedStore]) throws {
        for (id, store) in stores where try !Self.ready(db, id) {
            try store.enumerate(db) { row in
                try Task.checkCancellation()
                let existing = try Int.fetchOne(db, sql: """
                    SELECT revision FROM knowledge_documents WHERE feature = ? AND key = ? AND title = ?
                    """, arguments: [id.value, row.id.key.uuidString, row.title])
                if existing != row.revision { try update(db, row) }
            }
            try db.execute(sql: "INSERT INTO knowledge_ready VALUES (?)", arguments: [id.value])
        }
    }

    func remove(_ db: Database, _ id: RecordID) throws {
        try Self.remove(db, feature: id.feature, key: id.key.uuidString)
    }

    /// Module migrations run before projections are registered. Rebuild affected rows on first search.
    package static func invalidate(_ db: Database, feature: FeatureID, keys: [String]) throws {
        guard !keys.isEmpty, try db.tableExists("knowledge_ready") else { return }
        for key in keys {
            try remove(db, feature: feature, key: key)
        }
        try db.execute(sql: "DELETE FROM knowledge_ready WHERE feature = ?", arguments: [feature.value])
    }

    private static func remove(_ db: Database, feature: FeatureID, key: String) throws {
        let args: StatementArguments = [feature.value, key]
        try db.execute(sql: """
            DELETE FROM knowledge_search WHERE rowid IN (SELECT rowid FROM knowledge_documents WHERE feature = ? AND key = ?)
            """, arguments: args)
        try db.execute(sql: "DELETE FROM knowledge_documents WHERE feature = ? AND key = ?", arguments: args)
    }

    package func update(_ db: Database, _ row: WorkspaceRecord) throws {
        let (projection, project, notes) = lock.withLock { (projections[row.id.feature], projectID, noteID) }
        guard let projection, let source = projection.source(for: row) else {
            try db.execute(sql: "DELETE FROM knowledge_ready WHERE feature = ?", arguments: [row.id.feature.value])
            return
        }
        var edges = [(RecordID, KnowledgeLink.Relation)]()
        if let project {
            for key in row.resourceProjects { edges.append((RecordID(project, key: key), .project)) }
        }
        if row.id.feature == notes, let sources = row.values["sources"] {
            for value in sources.split(separator: ",") {
                if let key = UUID(uuidString: String(value)) {
                    edges.append((RecordID(row.id.feature, key: key), .source))
                }
            }
        }
        let internalKeys: Set<String> = ["captureText", "fetchPending", "sourceURL", "sourceDate", "sourceImage",
                                         "sourceBy", "followUp", "insightScope", "boardOrder", "projectProperties",
                                         "additionalRoots", "projectSources", "projectAccess", "createdAt", "reportedAt", "reportedRevision"]
        var local = row.values.filter { !internalKeys.contains($0.key) && !$0.key.hasPrefix("web") && !$0.key.hasPrefix("resource") }.values.filter { !$0.isEmpty && !source.text.contains($0) }
            .joined(separator: "\n")
        if row.id.feature == project {
            let properties = row.values.projectProperties.map { $0.name + " " + $0.value }
            local += "\n" + (properties + row.values.additionalRoots).joined(separator: "\n")
        }
        try Self.put(db, source: source, revision: row.revision, updated: row.updated ?? .distantPast,
                     sample: projection.embeddingText(for: row), local: local, scope: nil, edges: edges)
    }

    func update(_ db: Database, _ item: KnowledgeItem) throws {
        var edges = [(RecordID, KnowledgeLink.Relation)]()
        if let origin = item.origin { edges.append((origin, .origin)) }
        if let id = lock.withLock({ projectID }), let project = item.project {
            edges.append((RecordID(id, key: project), .project))
        }
        try Self.put(db, source: item.source, revision: item.revision, updated: item.updated,
                     sample: item.title + "\n" + item.text, local: "", scope: item.project, edges: edges)
    }

    private static func put(_ db: Database, source: CollaborationSource, revision: Int, updated: Date,
                            sample: String, local: String, scope: UUID?, edges: [(RecordID, KnowledgeLink.Relation)]) throws {
        let key = source.id.key.uuidString
        guard let row = try Int64.fetchOne(db, sql: """
            INSERT INTO knowledge_documents(feature,key,revision,title,body,updated,scope,sample) VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(feature,key) DO UPDATE SET revision=excluded.revision, title=excluded.title,
                body=excluded.body, updated=excluded.updated, scope=excluded.scope, sample=excluded.sample
            RETURNING rowid
            """, arguments: [source.id.feature.value, key, revision, source.title, source.text,
                             updated.timeIntervalSince1970, scope?.uuidString, String(sample.prefix(2048))])
        else { throw WorkspaceError.conflict }
        try db.execute(sql: "DELETE FROM knowledge_search WHERE rowid = ?", arguments: [row])
        try db.execute(sql: "INSERT INTO knowledge_search(rowid,shared,local) VALUES (?,?,?)",
                       arguments: [row, tokens(source.text), tokens(local)])
        try db.execute(sql: "DELETE FROM knowledge_vectors WHERE document = ?", arguments: [row])
        try db.execute(sql: "DELETE FROM knowledge_edges WHERE owner = ?", arguments: [row])
        for (id, relation) in edges where id != source.id {
            try db.execute(sql: "INSERT OR IGNORE INTO knowledge_edges VALUES (?,?,?,?)",
                           arguments: [row, id.feature.value, id.key.uuidString, relation.rawValue])
        }
    }
}

import Foundation
import GRDB
import RecallContracts

public struct LocalKnowledge: KnowledgeEngine {
    let storage: Storage
    let embedding: (any LocalEmbedding)?
    private let stores: [FeatureID: any IndexedStore]
    private let archive: (any NoteArchive)?
    public let adapters: [any KnowledgeAdapter]
    public var indexed: Set<FeatureID> { Set(stores.keys) }
    public var supportsEmbedding: Bool { embedding != nil }

    public init(storage: Storage, features: [Feature], embedding: (any LocalEmbedding)?,
                adapters: [any KnowledgeAdapter]) {
        self.storage = storage
        self.embedding = embedding
        self.adapters = adapters
        archive = features.first { $0.layout == .notes }?.reader as? any NoteArchive
        var backing = [FeatureID: any IndexedStore]()
        for feature in features where feature.searchable && feature.projection != nil {
            if storage.collections.contains(feature.id) {
                backing[feature.id] = CollectionName(rawValue: feature.id.value)
            } else {
                backing[feature.id] = feature.writer as? any IndexedStore
            }
        }
        stores = backing
        storage.index.register(features)
    }

    public func prepare() async throws {
        try Task.checkCancellation()
        let ready = try await storage.read { db in
            let keys = try String.fetchAll(db, sql: "SELECT feature FROM knowledge_ready")
            return indexed.isSubset(of: keys.map { FeatureID($0) })
        }
        if !ready {
            try await storage.write { db in try storage.index.prepare(db, stores: stores) }
        }
    }

    static func source(_ row: Row) throws -> CollaborationSource {
        guard let key = UUID(uuidString: row["key"]) else { throw WorkspaceError.unavailable }
        return CollaborationSource(id: RecordID(FeatureID(row["feature"] as String), key: key),
                                   title: row["title"], text: row["body"])
    }

    public func search(_ query: String, project: UUID?, excluding: RecordID?, semantic: Bool,
                       limit: Int) async throws -> [CollaborationSource] {
        try await search(query, project: project, excluding: excluding, semantic: semantic, limit: limit,
                         itemsOnly: false)
    }

    public func searchItems(_ query: String, project: UUID?, limit: Int) async throws -> [CollaborationSource] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return try await search(query, project: project, excluding: nil, semantic: false, limit: limit,
                                itemsOnly: true)
    }

    private func search(_ query: String, project: UUID?, excluding: RecordID?, semantic: Bool,
                        limit: Int, itemsOnly: Bool) async throws -> [CollaborationSource] {
        guard limit > 0 else { return [] }
        try await prepare()
        let terms = query.split(whereSeparator: \.isWhitespace)
        let count = min(limit, 200)
        let pattern = terms.map { "shared : " + KnowledgeIndex.phrase(String($0)) }.joined(separator: " OR ")
        let vector = semantic && !terms.isEmpty ? try await queryVector(query, project: project) : nil
        return try await storage.read { db in
            try Task.checkCancellation()
            var filter = "(d.scope IS NULL OR d.scope = ?) AND NOT (d.feature = ? AND d.key = ?)"
            var arguments: StatementArguments = [project?.uuidString, excluding?.feature.value ?? "",
                                                 excluding?.key.uuidString ?? ""]
            if itemsOnly {
                filter += " AND d.feature = ?"
                arguments += [KnowledgeItem.feature.value]
            }
            var sql = "SELECT d.* FROM knowledge_documents d WHERE " + filter + " ORDER BY d.updated DESC, d.rowid"
            if !pattern.isEmpty {
                sql = """
                    SELECT d.* FROM knowledge_search JOIN knowledge_documents d ON d.rowid = knowledge_search.rowid
                    WHERE \(filter) AND knowledge_search MATCH ? ORDER BY rank, d.updated DESC, d.rowid
                    """
                arguments += [pattern]
            }
            arguments += [count]
            let rows = try Row.fetchAll(db, sql: sql + " LIMIT ?", arguments: arguments)
            let literal = try rows.map(Self.source)
            guard let vector, let embedding else { return literal }
            let related = try Self.nearest(db, vector: vector, model: embedding.version, filter: filter,
                                           project: project, excluding: excluding, limit: count)
            // Reciprocal ranks keep keyword hits and cosine distances on comparable scales.
            var scores = [RecordID: Double]()
            var candidates = [CollaborationSource]()
            for list in [literal, related] {
                for (rank, source) in list.enumerated() {
                    if scores[source.id] == nil { candidates.append(source) }
                    scores[source.id, default: 0] += 1 / Double(60 + rank)
                }
            }
            return Array(candidates.sorted { scores[$0.id, default: 0] > scores[$1.id, default: 0] }.prefix(count))
        }
    }

    public func source(for id: RecordID, project: UUID?) async throws -> CollaborationSource? {
        try await prepare()
        return try await storage.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM knowledge_documents WHERE feature = ? AND key = ? AND (scope IS NULL OR scope = ?)
                """, arguments: [id.feature.value, id.key.uuidString, project?.uuidString]).map(Self.source)
        }
    }

    public func links(to id: RecordID, project: UUID?) async throws -> [KnowledgeLink] {
        try await prepare()
        let manual = try await archive?.related(to: id) ?? []
        return try await storage.read { db in
            let key = id.key.uuidString
            let rows = try Row.fetchAll(db, sql: """
                SELECT d.*, e.relation, 0 AS incoming FROM knowledge_edges e
                JOIN knowledge_documents o ON o.rowid = e.owner
                JOIN knowledge_documents d ON d.feature = e.feature AND d.key = e.key
                WHERE o.feature = ? AND o.key = ? AND (d.scope IS NULL OR d.scope = ?)
                UNION ALL
                SELECT d.*, e.relation, 1 AS incoming FROM knowledge_edges e
                JOIN knowledge_documents d ON d.rowid = e.owner
                WHERE e.feature = ? AND e.key = ? AND (d.scope IS NULL OR d.scope = ?)
                ORDER BY updated DESC, key
                """, arguments: [id.feature.value, key, project?.uuidString, id.feature.value, key, project?.uuidString])
            var links = [KnowledgeLink]()
            var seen = Set<RecordID>()
            for other in manual.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                if let row = try Row.fetchOne(db, sql: """
                    SELECT * FROM knowledge_documents WHERE feature = ? AND key = ? AND (scope IS NULL OR scope = ?)
                    """, arguments: [other.feature.value, other.key.uuidString, project?.uuidString]) {
                    links.append(KnowledgeLink(source: try Self.source(row), relation: .manual, incoming: false))
                    seen.insert(other)
                }
            }
            for row in rows {
                let source = try Self.source(row)
                if seen.insert(source.id).inserted, let relation = KnowledgeLink.Relation(rawValue: row["relation"]) {
                    links.append(KnowledgeLink(source: source, relation: relation, incoming: row["incoming"]))
                }
            }
            return links
        }
    }

    public func items(project: UUID?) async throws -> [KnowledgeItem] {
        try await storage.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM knowledge_items WHERE project IS NULL OR project = ? ORDER BY updated DESC, id
                """, arguments: [project?.uuidString])
            return try rows.map { row in
                guard let id = UUID(uuidString: row["id"]), let kind = KnowledgeItem.Kind(rawValue: row["kind"])
                else { throw WorkspaceError.unavailable }
                let data: Data? = row["origin"]
                let scope: String? = row["project"]
                return KnowledgeItem(id: id, kind: kind, revision: row["revision"],
                                     origin: try data.map { try JSONDecoder().decode(RecordID.self, from: $0) },
                                     updated: Date(timeIntervalSince1970: row["updated"]),
                                     project: scope.flatMap(UUID.init(uuidString:)), title: row["title"], text: row["body"])
            }
        }
    }

    public func save(_ item: KnowledgeItem) async throws -> KnowledgeItem {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.utf8.count <= 1024, item.text.utf8.count <= 1_048_576 else {
            throw WorkspaceError.invalid(L10n.text("请填写标题和内容，标题限 1 KB，正文限 1 MB。"))
        }
        return try await storage.write { db in
            try Task.checkCancellation()
            let key = item.id.uuidString
            let revision = try Int.fetchOne(db, sql: "SELECT revision FROM knowledge_items WHERE id = ?", arguments: [key])
            guard (revision ?? 0) == item.revision else { throw WorkspaceError.conflict }
            let saved = KnowledgeItem(id: item.id, kind: item.kind, revision: item.revision + 1, origin: item.origin,
                                      project: item.project, title: title, text: item.text)
            let origin = try item.origin.map { try JSONEncoder().encode($0) }
            try db.execute(sql: """
                INSERT INTO knowledge_items(id,kind,revision,title,body,project,origin,updated) VALUES (?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET title=excluded.title, body=excluded.body, project=excluded.project,
                    revision=excluded.revision, updated=excluded.updated, origin=excluded.origin, kind=excluded.kind
                """, arguments: [key, item.kind.rawValue, saved.revision, title, item.text, item.project?.uuidString,
                                 origin, saved.updated.timeIntervalSince1970])
            try storage.index.update(db, saved)
            return saved
        }
    }

    public func remove(_ item: KnowledgeItem) async throws {
        try await storage.write { db in
            try Task.checkCancellation()
            let key = item.id.uuidString
            try db.execute(sql: "DELETE FROM knowledge_items WHERE id = ? AND revision = ?", arguments: [key, item.revision])
            guard db.changesCount == 1 else { throw WorkspaceError.conflict }
            try storage.index.remove(db, item.source.id)
        }
    }
}

public struct LocalSessions: SessionArchive {
    static let searchMigration = Migration("agent.002") { db in
        try db.execute(sql: "CREATE VIRTUAL TABLE agent_search USING fts5(scope UNINDEXED, body, tokenize='ascii')")
        let rows = try Row.fetchCursor(db, sql: "SELECT scope, turns FROM agent_sessions")
        while let row = try rows.next() {
            let turns = try JSONDecoder().decode([CollaborationTurn].self, from: row["turns"])
            try index(db, scope: row["scope"], turns: turns)
        }
    }

    private static func index(_ db: Database, scope: String, turns: [CollaborationTurn]) throws {
        guard scope != "workspace" else { return }
        try db.execute(sql: "DELETE FROM agent_search WHERE scope = ?", arguments: [scope])
        guard !turns.isEmpty else { return }
        let body = turns.flatMap { [$0.question, $0.answer] }.joined(separator: "\n")
        try db.execute(sql: "INSERT INTO agent_search(scope, body) VALUES (?, ?)",
                       arguments: [scope, KnowledgeIndex.tokens(body)])
    }

    public func matching(_ terms: [String]) async throws -> [RecordID] {
        let query = terms.filter { !$0.isEmpty }.prefix(24).map(KnowledgeIndex.phrase).joined(separator: " OR ")
        guard !query.isEmpty else { return [] }
        return try await storage.read { db in
            let rows = try String.fetchAll(db, sql: """
                SELECT scope FROM agent_search WHERE agent_search MATCH ? ORDER BY rank LIMIT 60
                """, arguments: [query])
            return rows.compactMap { scope in
                let parts = scope.split(separator: ":")
                guard parts.count == 2, let key = UUID(uuidString: String(parts[1])) else { return nil }
                return RecordID(FeatureID(String(parts[0])), key: key)
            }
        }
    }

    static let migration = Migration("agent.001") { db in
        try db.execute(sql: """
            CREATE TABLE agent_sessions(scope TEXT PRIMARY KEY, revision INTEGER NOT NULL, turns BLOB NOT NULL)
            """)
    }

    private let storage: Storage
    public init(storage: Storage) { self.storage = storage }

    private func key(_ id: RecordID?) -> String {
        id.map { $0.feature.value + ":" + $0.key.uuidString } ?? "workspace"
    }

    public func load(for scope: RecordID?) async throws -> AgentSession {
        try await storage.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM agent_sessions WHERE scope = ?",
                                             arguments: [key(scope)]) else { return AgentSession() }
            return AgentSession(revision: row["revision"],
                                turns: try JSONDecoder().decode([CollaborationTurn].self, from: row["turns"]))
        }
    }

    public func save(_ session: AgentSession, for scope: RecordID?) async throws -> AgentSession {
        let data = try JSONEncoder().encode(session.turns)
        return try await storage.write { db in
            try Task.checkCancellation()
            let name = key(scope)
            let old = try Int.fetchOne(db, sql: "SELECT revision FROM agent_sessions WHERE scope = ?", arguments: [name])
            guard (old ?? 0) == session.revision else { throw WorkspaceError.conflict }
            try db.execute(sql: """
                INSERT INTO agent_sessions VALUES (?,?,?)
                ON CONFLICT(scope) DO UPDATE SET revision=excluded.revision, turns=excluded.turns
                """, arguments: [name, session.revision + 1, data])
            try Self.index(db, scope: name, turns: session.turns)
            return AgentSession(revision: session.revision + 1, turns: session.turns)
        }
    }
}

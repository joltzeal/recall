import Foundation
import GRDB
import RecallContracts
import RecallPlatform

private struct Receipt: Codable {
    var run: FilingRun
    var removed = [String: FilingFolder]()
    var created = [String: UUID]()
}

extension BookmarkRepository: FilingStoring {
    static let filing = Migration("bookmarks.011") { db in
        try db.execute(sql: """
            CREATE TABLE bookmarks_filing_state (
                id INTEGER PRIMARY KEY CHECK(id = 1), payload BLOB NOT NULL
            );
            CREATE TABLE bookmarks_filing_runs (
                id TEXT PRIMARY KEY, payload BLOB NOT NULL
            );
            CREATE TABLE bookmarks_filing_cache (
                record TEXT PRIMARY KEY REFERENCES bookmarks(id) ON DELETE CASCADE,
                revision INTEGER NOT NULL, model TEXT NOT NULL,
                summary TEXT NOT NULL, vector BLOB NOT NULL
            );
            """)
    }

    private static func state(_ db: Database) throws -> FilingState {
        guard let data = try Data.fetchOne(db, sql: "SELECT payload FROM bookmarks_filing_state") else {
            var state = FilingState()
            let excluded = try Row.fetchAll(db, sql: "SELECT name, record FROM bookmarks_folder_members WHERE excluded = 1")
            for row in excluded {
                if let id = UUID(uuidString: row["record"]) {
                    state.folders[row["name"], default: FilingFolder()].excluded.insert(id)
                }
            }
            return state
        }
        return try JSONDecoder().decode(FilingState.self, from: data)
    }

    private static func save(_ state: FilingState, db: Database) throws {
        var state = state
        state.version = UUID()
        try db.execute(sql: "INSERT OR REPLACE INTO bookmarks_filing_state VALUES (1, ?)",
                       arguments: [try JSONEncoder().encode(state)])
    }

    func filingState() async throws -> FilingState {
        try await storage.read(Self.state)
    }

    func filingHistory() async throws -> [FilingRun] {
        try await storage.read { db in
            try Data.fetchAll(db, sql: "SELECT payload FROM bookmarks_filing_runs ORDER BY rowid DESC").map {
                try JSONDecoder().decode(Receipt.self, from: $0).run
            }
        }
    }

    func filingCache() async throws -> [UUID: FilingCache] {
        try await storage.read { db in
            var cache = [UUID: FilingCache]()
            let data = try Row.fetchCursor(db, sql: """
                SELECT c.* FROM bookmarks_filing_cache c JOIN bookmarks b ON b.id = c.record
                WHERE b.deletedAt IS NULL AND b.revision = c.revision
                """)
            while let row = try data.next() {
                guard let id = UUID(uuidString: row["record"]),
                      let vector = try? JSONDecoder().decode([Float].self, from: row["vector"]) else { continue }
                cache[id] = FilingCache(id: id, revision: row["revision"], model: row["model"],
                                        summary: row["summary"], vector: vector)
            }
            return cache
        }
    }

    func cacheFiling(_ entries: [FilingCache]) async throws {
        guard !entries.isEmpty else { return }
        try await storage.write { db in
            let statement = try db.makeStatement(sql: """
                INSERT OR REPLACE INTO bookmarks_filing_cache(record, revision, model, summary, vector)
                SELECT id, revision, ?, ?, ? FROM bookmarks WHERE id = ? AND revision = ? AND deletedAt IS NULL
                """)
            for entry in entries {
                try Task.checkCancellation()
                try statement.execute(arguments: [entry.model, entry.summary, try JSONEncoder().encode(entry.vector),
                                                  entry.id.uuidString, entry.revision])
            }
        }
    }

    // Folder and stack edits only change placement. Reuse the approved image description
    // when this card becomes a folder example. Actual content edits invalidate it by revision.
    private static func carryCache(_ drafts: [Draft], db: Database) throws {
        let update = try db.makeStatement(sql: """
            UPDATE bookmarks_filing_cache SET revision = revision + 1 WHERE record = ? AND revision = ?
            """)
        for draft in drafts {
            try update.execute(arguments: [draft.id.key.uuidString, draft.expectedRevision])
        }
    }

    func editFolder(_ path: String, locked: Bool, detail: String, version: UUID?) async throws {
        try await storage.write { db in
            var state = try Self.state(db)
            guard state.version == version, !path.isEmpty else { throw WorkspaceError.conflict }
            state.folders[path, default: FilingFolder()].locked = locked
            state.folders[path]?.detail = String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
            try Self.save(state, db: db)
        }
    }

    static func recordExclusions(_ keys: Set<UUID>, topic: String, db: Database) throws {
        guard let name = try String.fetchOne(db, sql: "SELECT name FROM bookmarks_folder_members WHERE topic = ? LIMIT 1",
                                             arguments: [topic]) else { return }
        var state = try state(db)
        state.folders[name, default: FilingFolder()].excluded.formUnion(keys)
        try save(state, db: db)
    }

    // Called under the document writer's transaction. A failed revision check also rolls back feedback.
    static func manualChanges(_ drafts: [Draft], db: Database) throws {
        let changed = drafts.filter { $0.originalFolder != $0.values["collectionFolder"] }
        guard !changed.isEmpty else { return }
        try carryCache(changed, db: db)
        var state = try state(db)
        if let rename = changed.first?.folderRename {
            let paths = state.folders.keys.filter { $0 == rename.from || $0.hasPrefix(rename.from + "/") }
            for path in paths {
                state.folders[rename.to + path.dropFirst(rename.from.count)] = state.folders.removeValue(forKey: path)
            }
            state.dismissed.insert(SmartFolder.key(rename.from))
            state.dismissed.remove(SmartFolder.key(rename.to))
        } else {
            for draft in changed {
                let key = draft.id.key
                if let old = draft.originalFolder {
                    state.folders[old, default: FilingFolder()].excluded.insert(key)
                    state.folders[old]?.preferred.remove(key)
                }
                if let path = draft.values["collectionFolder"] {
                    state.folders[path, default: FilingFolder()].preferred.insert(key)
                    state.folders[path]?.excluded.remove(key)
                    state.dismissed.remove(SmartFolder.key(path))
                    state.held.remove(key)
                } else {
                    state.held.insert(key)
                }
            }
        }
        try save(state, db: db)
    }

    private static func drafts(_ moves: [FilingMove]) throws -> [Draft] {
        guard !moves.isEmpty else { throw WorkspaceError.conflict }
        return try moves.map { move in
            if let path = move.destination {
                let parts = path.components(separatedBy: "/")
                guard parts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                      !path.contains(where: \.isNewline) else {
                    throw WorkspaceError.invalid(L10n.text("请输入不含斜杠的文件夹名称。"))
                }
            }
            var draft = Draft(editing: move.row)
            draft.preservesUpdateDate = true
            draft.values["collectionFolder"] = move.destination
            if move.split {
                for key in ["stackID", "stackName", "stackOrder"] { draft.values[key] = nil }
            }
            return draft
        }
    }

    func commitFiling(_ moves: [FilingMove], kind: FilingRun.Kind, version: UUID?, source: String?) async throws {
        let drafts = try Self.drafts(moves)
        let run = FilingRun(kind, changes: moves.map { FilingRun.Change($0.row, to: $0.destination, split: $0.split) })
        _ = try await store.organize(drafts, allowedKeys: Self.filingKeys) { db in
            var state = try Self.state(db)
            guard state.version == version else { throw WorkspaceError.conflict }
            try Self.carryCache(drafts, db: db)
            var receipt = Receipt(run: run)
            var sources = Set(moves.map(\.row.filingPath)).subtracting([""])
            if kind == .merge || kind == .dissolve {
                guard let source, !source.isEmpty else { throw WorkspaceError.conflict }
                let members = try String.fetchAll(db, sql: """
                    SELECT id FROM bookmarks WHERE deletedAt IS NULL AND
                    (json_extract(CAST(payload AS TEXT), '$.collectionFolder') = ?
                    OR instr(json_extract(CAST(payload AS TEXT), '$.collectionFolder'), ?) = 1)
                    """, arguments: [source, source + "/"])
                guard Set(members) == Set(moves.map { $0.row.id.key.uuidString }) else { throw WorkspaceError.conflict }
                sources.insert(source)
                sources.formUnion(state.folders.keys.filter { $0.hasPrefix(source + "/") })
                for path in sources {
                    if let folder = state.folders.removeValue(forKey: path) { receipt.removed[path] = folder }
                    state.dismissed.insert(SmartFolder.key(path))
                }
            } else if !sources.isEmpty {
                throw WorkspaceError.conflict
            }
            if sources.isEmpty { try Self.checkStacks(moves, db: db) }
            let existing = try Self.paths(db)
            for move in moves {
                let id = move.row.id.key
                guard let path = move.destination else {
                    state.held.insert(id)
                    continue
                }
                guard !state.locked(path) else { throw WorkspaceError.conflict }
                if kind == .automatic {
                    guard !state.held.contains(id), !state.dismissed.contains(SmartFolder.key(path)),
                          state.folders[path]?.excluded.contains(id) != true, !move.split else {
                        throw WorkspaceError.conflict
                    }
                }
                if state.folders[path] == nil {
                    let generated = !existing.contains(path)
                    let folder = FilingFolder(generated: generated, detail: generated ? move.detail : "")
                    state.folders[path] = folder
                    receipt.created[path] = folder.id
                }
                state.held.remove(id)
            }
            try Self.save(state, db: db)
            try db.execute(sql: "INSERT INTO bookmarks_filing_runs VALUES (?, ?)",
                           arguments: [run.id.uuidString, try JSONEncoder().encode(receipt)])
        }
    }

    private static func checkStacks(_ moves: [FilingMove], db: Database) throws {
        let grouped = Dictionary(grouping: moves.filter { !$0.split && $0.row.values["stackID"] != nil }) {
            $0.row.values["stackID"]
        }
        for (key, items) in grouped {
            let count = try Int.fetchOne(db, sql: """
                SELECT count(*) FROM bookmarks WHERE deletedAt IS NULL
                  AND json_extract(CAST(payload AS TEXT), '$.stackID') = ?
                """, arguments: [key])
            guard count == items.count, Set(items.map(\.destination)).count == 1 else {
                throw WorkspaceError.conflict
            }
        }
    }

    private static let filingKeys: Set<String> = ["collectionFolder", "stackID", "stackName", "stackOrder"]

    private static func paths(_ db: Database) throws -> Set<String> {
        let paths = try String.fetchAll(db, sql: """
            SELECT DISTINCT json_extract(CAST(payload AS TEXT), '$.collectionFolder') FROM bookmarks
            WHERE deletedAt IS NULL AND json_extract(CAST(payload AS TEXT), '$.collectionFolder') IS NOT NULL
            """)
        return Set(paths)
    }

    func undoFiling(_ id: UUID) async throws {
        let original = try await storage.read { db -> Receipt in
            guard let data = try Data.fetchOne(db, sql: "SELECT payload FROM bookmarks_filing_runs WHERE id = ?",
                                               arguments: [id.uuidString]) else { throw WorkspaceError.conflict }
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        guard !original.run.undone else { throw WorkspaceError.conflict }
        let changes = Dictionary(uniqueKeysWithValues: original.run.changes.map { ($0.id, $0) })
        let rows = try await records(keys: Set(changes.keys))
        guard changes.count == rows.count else { throw WorkspaceError.conflict }
        let drafts = try rows.map { row -> Draft in
            guard let change = changes[row.id.key], row.revision == change.revision,
                  row.values["collectionFolder"] == change.after else { throw WorkspaceError.conflict }
            var draft = Draft(editing: row)
            draft.preservesUpdateDate = true
            draft.values["collectionFolder"] = change.before
            if let stack = change.stack { draft.values.merge(stack) { _, new in new } }
            return draft
        }
        _ = try await store.organize(drafts, allowedKeys: Self.filingKeys) { db in
            var state = try Self.state(db)
            try Self.carryCache(drafts, db: db)
            var receipt = original
            for (path, folder) in original.removed {
                guard state.folders[path] == nil else { throw WorkspaceError.conflict }
                state.folders[path] = folder
            }
            for change in changes.values {
                if change.before == nil { state.held.insert(change.id) }
                else { state.held.remove(change.id) }
                if let path = change.before { state.dismissed.remove(SmartFolder.key(path)) }
            }
            for (path, folderID) in original.created where state.folders[path]?.id == folderID {
                let members = try String.fetchAll(db, sql: """
                    SELECT id FROM bookmarks WHERE deletedAt IS NULL
                      AND json_extract(CAST(payload AS TEXT), '$.collectionFolder') = ?
                    """, arguments: [path])
                if members.allSatisfy({ UUID(uuidString: $0).map { changes[$0] != nil } == true }) {
                    state.folders[path] = nil
                }
            }
            receipt.run.undone = true
            try Self.save(state, db: db)
            try db.execute(sql: "UPDATE bookmarks_filing_runs SET payload = ? WHERE id = ?",
                           arguments: [try JSONEncoder().encode(receipt), id.uuidString])
        }
    }
}

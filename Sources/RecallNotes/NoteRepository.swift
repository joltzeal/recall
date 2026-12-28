import Foundation
import GRDB
import RecallContracts
import RecallPlatform

struct NoteRepository: InboxCounting, TransactionalRecordWriter, NoteArchive, RecordBatchReading {
    let storage: Storage
    let store: DocumentStore
    var trash: (any RecordTrash)? { store.trash }

    init(storage: Storage) {
        self.storage = storage
        store = DocumentStore(.notes, storage: storage, normalize: NoteFields.normalize)
    }

    static let files = Migration("notes.006") { db in
        try db.execute(sql: """
            CREATE TABLE notes_files (
                note TEXT NOT NULL REFERENCES notes(id), token TEXT NOT NULL,
                name TEXT NOT NULL, content BLOB NOT NULL, PRIMARY KEY(note, token)
            )
            """)
    }

    static let contentHistory = Migration("notes.005") { db in
        try db.execute(sql: """
            DROP TRIGGER notes_snapshot;
            CREATE TRIGGER notes_snapshot BEFORE UPDATE OF title, summary, payload ON notes BEGIN
                INSERT INTO notes_history VALUES (old.id, old.revision, old.title, old.summary, old.payload, old.updated);
            END;
            """)
    }

    static let migration = Migration("notes.003") { db in
        try db.execute(sql: """
            CREATE TABLE notes_history (
                note TEXT NOT NULL REFERENCES notes(id), revision INTEGER NOT NULL,
                title TEXT NOT NULL, summary TEXT NOT NULL, payload BLOB NOT NULL, updated REAL NOT NULL,
                PRIMARY KEY(note, revision)
            );
            CREATE TRIGGER notes_snapshot BEFORE UPDATE ON notes BEGIN
                INSERT INTO notes_history VALUES (old.id, old.revision, old.title, old.summary, old.payload, old.updated);
            END;
            CREATE TABLE notes_images (
                id TEXT PRIMARY KEY NOT NULL, note TEXT NOT NULL REFERENCES notes(id), image BLOB NOT NULL
            );
            CREATE TABLE notes_links (
                first TEXT NOT NULL, second TEXT NOT NULL,
                PRIMARY KEY(first, second), CHECK(first < second)
            );
            CREATE INDEX notes_links_reverse ON notes_links(second, first);
            """)
    }

    func list(query: String) async throws -> [WorkspaceRecord] { try await store.list(query: query) }
    func records(keys: Set<UUID>) async throws -> [WorkspaceRecord] { try await store.records(keys: keys) }
    func inboxCount() async throws -> Int { try await store.inboxCount() }

    func save(_ draft: Draft) async throws -> WorkspaceRecord {
        try await save(draft) { _, _ in }
    }

    func save(_ draft: Draft, inTransaction: @escaping @Sendable (Database, WorkspaceRecord) throws -> Void) async throws -> WorkspaceRecord {
        var pending = try NoteFields.preparingImage(in: draft)
        if let key = pending.values["noteFolderID"] {
            guard let id = UUID(uuidString: key) else { throw WorkspaceError.invalid(L10n.text("无效的笔记文件夹。")) }
            pending.values["noteFolderID"] = id.uuidString
        }
        return try await store.save(pending) { [captured = pending.image, files = pending.noteFiles] db, saved in
            let id = saved.id.key.uuidString
            if let folder = saved.noteFolderID, saved.revision == 1 {
                _ = try Self.folder(folder, in: db)
            }
            try NoteFields.validateMetadata(saved) {
                // notes_snapshot captured the exact pre-update payload in this transaction.
                guard saved.revision > 1, let payload = try Data.fetchOne(db, sql: """
                    SELECT payload FROM notes_history WHERE note = ? AND revision = ?
                    """, arguments: [id, saved.revision - 1]) else { return [:] }
                return try JSONDecoder().decode(Values.self, from: payload)
            }
            try Self.saveFiles(files, for: saved, in: db)
            try inTransaction(db, saved)
            guard let key = saved.values["imageID"] else { return }
            guard UUID(uuidString: key) != nil else { throw WorkspaceError.invalid(L10n.text("截图标识无效。")) }
            if let captured {
                try db.execute(sql: "INSERT INTO notes_images VALUES (?, ?, ?)", arguments: [key, id, captured])
            } else if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM notes_images WHERE id = ? AND note = ?)",
                                        arguments: [key, id]) != true {
                throw WorkspaceError.invalid(L10n.text("找不到此笔记的截图。"))
            }
        }
    }

    private static func saveFiles(_ files: [String: NoteFileSource], for saved: WorkspaceRecord, in db: Database) throws {
        guard !files.isEmpty else { return }
        let keys = NoteFile.keys(in: saved.values["body"] ?? "")
        let note = saved.id.key.uuidString
        // Keep earlier files immutable for historical revisions.
        for (key, source) in files where keys.contains(key) {
            switch source {
            case .pasted(let file):
                guard file.data.count <= NoteFile.maxBytes else { throw WorkspaceError.invalid(L10n.text("单个文件不能超过 20 MB。")) }
                try db.execute(sql: "INSERT INTO notes_files (note, token, name, content) VALUES (?, ?, ?, ?)",
                               arguments: [note, key, file.name, file.data])
            case .merged(let owner):
                guard saved.noteSources.contains(owner) else { throw WorkspaceError.unavailable }
                try db.execute(sql: """
                    INSERT INTO notes_files (note, token, name, content)
                    SELECT ?, token, name, content FROM notes_files WHERE note = ? AND token = ?
                    """, arguments: [note, owner.key.uuidString, key])
            }
        }
    }

    func file(for id: RecordID, key: String) async throws -> NoteFile {
        guard id.feature == Notes.id else { throw WorkspaceError.unavailable }
        return try await storage.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT name, content FROM notes_files WHERE note = ? AND token = ?",
                                             arguments: [id.key.uuidString, key]) else { throw WorkspaceError.unavailable }
            return NoteFile(name: row["name"], data: row["content"])
        }
    }

    func image(for id: RecordID, key: UUID) async throws -> Data {
        guard id.feature == Notes.id else { throw WorkspaceError.unavailable }
        return try await storage.read { db in
            guard let bytes = try Data.fetchOne(db, sql: "SELECT image FROM notes_images WHERE id = ? AND note = ?",
                                                arguments: [key.uuidString, id.key.uuidString]) else {
                throw WorkspaceError.unavailable
            }
            return bytes
        }
    }

    func revisions(for id: RecordID, before: Int, limit: Int) async throws -> [WorkspaceRecord] {
        guard id.feature == Notes.id, limit > 0 else { throw WorkspaceError.unavailable }
        return try await storage.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM notes_history WHERE note = ? AND revision < ? ORDER BY revision DESC LIMIT ?
                """, arguments: [id.key.uuidString, before, min(50, limit)])
            return try rows.map { row in
                WorkspaceRecord(id: id, revision: row["revision"], title: row["title"], subtitle: row["summary"],
                                values: try JSONDecoder().decode(Values.self, from: row["payload"]),
                                updated: Date(timeIntervalSince1970: row["updated"]))
            }
        }
    }

    private func key(_ id: RecordID) -> String { id.feature.value + ":" + id.key.uuidString }

    func related(to id: RecordID) async throws -> Set<RecordID> {
        let value = key(id)
        return try await storage.read { db in
            let keys = try String.fetchAll(db, sql: """
                SELECT second FROM notes_links WHERE first = ?
                UNION ALL SELECT first FROM notes_links WHERE second = ?
                """, arguments: [value, value])
            return try Set(keys.map { key in
                let pair = key.split(separator: ":", maxSplits: 1)
                guard pair.count == 2, let uuid = UUID(uuidString: String(pair[1])) else {
                    throw WorkspaceError.invalid(L10n.text("记录关联损坏。"))
                }
                return RecordID(FeatureID(String(pair[0])), key: uuid)
            })
        }
    }

    func setLink(_ first: RecordID, _ second: RecordID, enabled: Bool) async throws {
        guard first != second else { throw WorkspaceError.invalid(L10n.text("请选择另一条记录。")) }
        let pair = [key(first), key(second)].sorted()
        try await storage.write { db in
            let sql = enabled ? "INSERT INTO notes_links VALUES (?, ?) ON CONFLICT DO NOTHING"
                              : "DELETE FROM notes_links WHERE first = ? AND second = ?"
            try db.execute(sql: sql, arguments: StatementArguments(pair))
        }
    }
}

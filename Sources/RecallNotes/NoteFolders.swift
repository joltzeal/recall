import Foundation
import GRDB
import RecallContracts
import RecallPlatform

extension NoteRepository: NoteFiling {
    static let folderMigration = Migration("notes.007") { db in
        try db.execute(sql: """
            CREATE TABLE notes_folders (
                id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, projectID TEXT,
                revision INTEGER NOT NULL CHECK (revision > 0)
            );
            CREATE INDEX notes_folder_members ON notes(json_extract(CAST(payload AS TEXT), '$.noteFolderID'))
                WHERE deletedAt IS NULL;
            """)
    }

    private static func decodeFolder(_ row: Row) throws -> NoteFolder {
        guard let id = UUID(uuidString: row["id"]) else { throw WorkspaceError.unavailable }
        let project: String? = row["projectID"]
        return NoteFolder(id: id, name: row["name"], projectID: project.flatMap(UUID.init(uuidString:)),
                          revision: row["revision"])
    }

    static func folder(_ id: UUID, in db: Database) throws -> NoteFolder {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM notes_folders WHERE id = ?",
                                         arguments: [id.uuidString]) else { throw WorkspaceError.conflict }
        return try decodeFolder(row)
    }

    func folders() async throws -> [NoteFolder] {
        try await storage.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM notes_folders ORDER BY rowid DESC").map(Self.decodeFolder)
        }
    }

    func apply(_ change: NoteChange) async throws -> [WorkspaceRecord] {
        let drafts = change.records.compactMap { row -> Draft? in
            var draft = Draft(editing: row)
            draft.preservesUpdateDate = true
            switch change {
            case .create(let folder, _):
                draft.values["noteFolderID"] = folder.id.uuidString
                if let project = folder.projectID { draft.values["projectID"] = project.uuidString }
            case .move(_, let folder):
                draft.values["noteFolderID"] = folder?.id.uuidString
                if let project = folder?.projectID { draft.values["projectID"] = project.uuidString }
            case .dissolve:
                draft.values["noteFolderID"] = nil
            case .linkNote(_, let project):
                draft.values["projectID"] = project.uuidString
            case .linkFolder(_, _, let project):
                draft.values["projectID"] = project?.uuidString
            case .rename: return nil
            }
            return draft.values == row.values ? nil : draft
        }
        return try await store.organize(drafts, allowedKeys: ["projectID", "noteFolderID"]) { db in
            try Self.updateFolder(change, in: db)
        }
    }

    private static func updateFolder(_ change: NoteChange, in db: Database) throws {
        switch change {
        case .create(let folder, _):
            try db.execute(sql: "INSERT INTO notes_folders (id, name, projectID, revision) VALUES (?, ?, ?, 1)",
                           arguments: [folder.id.uuidString, try name(folder.name), folder.projectID?.uuidString])
        case .rename(let folder, let title):
            try db.execute(sql: "UPDATE notes_folders SET name = ?, revision = revision + 1 WHERE id = ? AND revision = ?",
                           arguments: [try name(title), folder.id.uuidString, folder.revision])
            guard db.changesCount == 1 else { throw WorkspaceError.conflict }
        case .move(_, let destination):
            if let destination, try folder(destination.id, in: db) != destination { throw WorkspaceError.conflict }
        case .linkFolder(let folder, let members, let project):
            try checkMembers(members, of: folder, in: db)
            try db.execute(sql: "UPDATE notes_folders SET projectID = ?, revision = revision + 1 WHERE id = ?",
                           arguments: [project?.uuidString, folder.id.uuidString])
        case .dissolve(let folder, let members):
            try checkMembers(members, of: folder, in: db)
            try db.execute(sql: "DELETE FROM notes_folders WHERE id = ?", arguments: [folder.id.uuidString])
        case .linkNote: break
        }
    }

    // A filtered list or a concurrent move must never apply a partial folder operation.
    private static func checkMembers(_ members: [WorkspaceRecord], of expected: NoteFolder, in db: Database) throws {
        guard try folder(expected.id, in: db) == expected else { throw WorkspaceError.conflict }
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, revision FROM notes WHERE deletedAt IS NULL
                AND json_extract(CAST(payload AS TEXT), '$.noteFolderID') = ?
            """, arguments: [expected.id.uuidString])
        let revisions = Dictionary(uniqueKeysWithValues: rows.map { ($0["id"] as String, $0["revision"] as Int) })
        guard members.count == rows.count, Set(members.map(\.id)).count == members.count,
              members.allSatisfy({ revisions[$0.id.key.uuidString] == $0.revision && $0.noteFolderID == expected.id })
        else { throw WorkspaceError.conflict }
    }

    private static func name(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.contains(where: \.isNewline) else {
            throw WorkspaceError.invalid(L10n.text("文件夹名称需为 1 至 80 个字符。"))
        }
        return name
    }
}

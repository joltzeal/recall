import Foundation
import GRDB
import RecallContracts
import RecallPlatform

extension BookmarkRepository: SmartFolderStoring {
    static let folders = Migration("bookmarks.009") { db in
        try db.execute(sql: """
            CREATE TABLE bookmarks_folder_jobs (
                record TEXT PRIMARY KEY REFERENCES bookmarks(id) ON DELETE CASCADE
            );
            CREATE TABLE bookmarks_folder_members (
                topic TEXT NOT NULL, name TEXT NOT NULL,
                record TEXT NOT NULL REFERENCES bookmarks(id) ON DELETE CASCADE,
                excluded INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(topic, record)
            );
            CREATE INDEX bookmarks_folder_record ON bookmarks_folder_members(record);
            """)
    }

    static func trackAnalysis(_ saved: WorkspaceRecord, requested: Bool, in db: Database) throws {
        let key = saved.id.key.uuidString
        if saved.values["insight"] == nil {
            try db.execute(sql: "DELETE FROM bookmarks_folder_members WHERE record = ? AND excluded = 0", arguments: [key])
            if saved.values["url"] != nil {
                try db.execute(sql: "DELETE FROM bookmarks_folder_jobs WHERE record = ?", arguments: [key])
            }
        }
        if requested {
            try db.execute(sql: "INSERT OR IGNORE INTO bookmarks_folder_jobs(record) VALUES (?)", arguments: [key])
        }
    }

    func pendingAnalysis() async throws -> [UUID] {
        try await storage.read { db in
            try String.fetchAll(db, sql: """
                SELECT record FROM bookmarks_folder_jobs j JOIN bookmarks b ON b.id = j.record
                WHERE b.deletedAt IS NULL AND json_extract(CAST(b.payload AS TEXT), '$.mediaPending') IS NULL
                ORDER BY j.rowid
                """).compactMap(UUID.init(uuidString:))
        }
    }

    func smartFolders() async throws -> [SmartFolder] {
        try await storage.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT topic, name, record FROM bookmarks_folder_members m JOIN bookmarks b ON b.id = m.record
                WHERE b.deletedAt IS NULL AND m.excluded = 0 ORDER BY m.rowid
                """)
            var groups = [String: SmartFolder]()
            for row in rows {
                guard let key = UUID(uuidString: row["record"]) else { continue }
                let topic: String = row["topic"]
                groups[topic, default: SmartFolder(name: row["name"], members: [])].members.insert(key)
            }
            return groups.values.filter { $0.members.count >= 2 }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    func exclude(_ members: Set<UUID>, from folder: String) async throws {
        try await storage.write { db in
            for key in members {
                try Task.checkCancellation()
                try db.execute(sql: """
                    UPDATE bookmarks_folder_members SET excluded = 1
                    WHERE topic = ? AND record = ? AND excluded = 0
                    """, arguments: [folder, key.uuidString])
                guard db.changesCount == 1 else { throw WorkspaceError.conflict }
            }
            try Self.recordExclusions(members, topic: folder, db: db)
        }
    }

    func finishAnalysis(_ source: WorkspaceRecord, topic: String?, related: [WorkspaceRecord]) async throws {
        try await storage.write { db in
            try Task.checkCancellation()
            let key = source.id.key.uuidString
            let rows = [source] + related
            for row in rows {
                let revision = try Int.fetchOne(db, sql: "SELECT revision FROM bookmarks WHERE id = ? AND deletedAt IS NULL",
                                                arguments: [row.id.key.uuidString])
                guard revision == row.revision else { throw WorkspaceError.conflict }
            }
            try db.execute(sql: "DELETE FROM bookmarks_folder_jobs WHERE record = ?", arguments: [key])
            guard let topic, !related.isEmpty else { return }
            let id = SmartFolder.key(topic)
            let exclusions = Set(try String.fetchAll(db, sql: """
                SELECT record FROM bookmarks_folder_members WHERE topic = ? AND excluded = 1
                """, arguments: [id]))
            let eligible = Set(rows.map(\.id.key.uuidString)).subtracting(exclusions)
            guard eligible.contains(key), eligible.count >= 2 else { return }
            for record in eligible {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO bookmarks_folder_members(topic, name, record) VALUES (?, ?, ?)
                    """, arguments: [id, topic, record])
            }
        }
    }
}

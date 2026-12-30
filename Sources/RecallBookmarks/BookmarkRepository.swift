import Foundation
import GRDB
import RecallContracts
import RecallPlatform

struct BookmarkRepository: RecordWriter, InboxCounting, CollectionReading, CollectionOrganizing, XPostImageReading {
    let store: DocumentStore
    let storage: Storage
    var trash: (any RecordTrash)? { store.trash }

    static let assets = Migration("bookmarks.005") { db in
        try db.execute(sql: """
            CREATE TABLE bookmarks_originals (
                owner TEXT NOT NULL REFERENCES bookmarks(id), part INTEGER NOT NULL, bytes BLOB NOT NULL,
                PRIMARY KEY(owner, part)
            );
            CREATE TABLE bookmarks_previews (
                owner TEXT PRIMARY KEY REFERENCES bookmarks(id), bytes BLOB NOT NULL
            );
            """)
    }

    static let sharedFiles = Migration("bookmarks.006") { db in
        try db.execute(sql: """
            CREATE TABLE bookmarks_file_links (
                record TEXT PRIMARY KEY REFERENCES bookmarks(id),
                original TEXT NOT NULL REFERENCES bookmarks(id),
                digest TEXT NOT NULL
            );
            CREATE INDEX bookmarks_file_digest ON bookmarks_file_links(digest);
            """)
    }

    static let posts = Migration("bookmarks.007") { db in
        try db.execute(sql: """
            CREATE TABLE bookmarks_post_images (
                owner TEXT NOT NULL REFERENCES bookmarks(id) ON DELETE CASCADE,
                role TEXT NOT NULL, bytes BLOB NOT NULL, PRIMARY KEY(owner, role)
            )
            """)
        // Keep legacy duplicates independently editable, including items in the trash.
        let rows = try Row.fetchAll(db, sql: "SELECT id, summary FROM bookmarks WHERE identity IS NOT NULL")
        for row in rows {
            let address: String = row["summary"]
            guard let url = URL(string: address), let link = XPostLink(url) else { continue }
            try db.execute(sql: "UPDATE bookmarks SET identity = ? WHERE id = ?",
                           arguments: [link.identity, row["id"] as String])
        }
    }

    static let profiles = Migration("bookmarks.008") { db in
        let rows = try Row.fetchAll(db, sql: "SELECT id, summary FROM bookmarks WHERE identity IS NOT NULL")
        for row in rows {
            let address: String = row["summary"]
            guard let url = URL(string: address), let link = XProfileLink(url) else { continue }
            try db.execute(sql: "UPDATE bookmarks SET identity = ? WHERE id = ?",
                           arguments: [link.identity, row["id"] as String])
        }
    }

    static let webPageText = Migration("bookmarks.010") { db in
        let keys = try String.fetchAll(db, sql: """
            SELECT id FROM bookmarks WHERE json_extract(CAST(payload AS TEXT), '$.sourceText') IS NOT NULL
            """)
        var changed = [String]()
        for key in keys {
            guard let data = try Data.fetchOne(db, sql: "SELECT payload FROM bookmarks WHERE id = ?", arguments: [key]) else {
                continue
            }
            var fields = try JSONDecoder().decode(Values.self, from: data)
            guard fields.webResource?.isWebPage == true else { continue }
            // Recompute automatic tags without page navigation or other extracted text.
            Bookmarks.classify(&fields, kind: .web)
            try db.execute(sql: "UPDATE bookmarks SET payload = ?, revision = revision + 1 WHERE id = ?",
                           arguments: [try JSONEncoder().encode(fields), key])
            changed.append(key)
        }
        try KnowledgeIndex.invalidate(db, feature: CollectionName.bookmarks.id, keys: changed)
    }

    func postImages(for id: RecordID, revision: Int, compact: Bool) async throws -> [String: Data] {
        guard id.feature == CollectionName.bookmarks.id else { throw WorkspaceError.unavailable }
        return try await storage.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT role, bytes FROM bookmarks_post_images JOIN bookmarks ON id = owner
                WHERE owner = ? AND revision = ? AND deletedAt IS NULL
                  AND (? = 0 OR role IN ('avatar', 'media1', 'media2', 'media3', 'quote'))
                UNION ALL
                SELECT 'media0', bytes FROM bookmarks_previews JOIN bookmarks ON id = owner
                WHERE owner = ? AND revision = ? AND deletedAt IS NULL
                """, arguments: [id.key.uuidString, revision, compact, id.key.uuidString, revision])
            var result = [String: Data]()
            for row in rows { result[row["role"]] = row["bytes"] }
            return result
        }
    }

    func organize(_ drafts: [Draft]) async throws -> [WorkspaceRecord] {
        try await store.organize(drafts, allowedKeys: [
            "rating", "tags", "excludedTags", "annotation", "collectionFolder", "projectID", "stackID", "stackOrder", "stackName"
        ]) { db in
            try Self.manualChanges(drafts, db: db)
        }
    }

    func list(query: String) async throws -> [WorkspaceRecord] { try await store.list(query: query) }
    func records(keys: Set<UUID>) async throws -> [WorkspaceRecord] { try await store.records(keys: keys) }
    func inboxCount() async throws -> Int { try await store.inboxCount() }
    func pendingSources() async throws -> [WorkspaceRecord] { try await store.pendingSources() }

    func save(_ draft: Draft) async throws -> WorkspaceRecord {
        var input = draft
        if input.expectedRevision == nil, input.values["batchDate"] == nil {
            input.values["batchDate"] = String(Date().timeIntervalSince1970)
        }
        if let preview = draft.preview {
            input.values["previewAspect"] = String(preview.aspect)
        } else if draft.originalAddress != draft.values["url"]?.trimmingCharacters(in: .whitespacesAndNewlines) {
            input.values.removeValue(forKey: "previewAspect")
        }
        let needsOriginal = input.values["url"] == nil && input.values["collectionKind"] != CollectionKind.text.rawValue
        guard (draft.original != nil) == (needsOriginal && draft.expectedRevision == nil) else {
            throw WorkspaceError.invalid(L10n.text("请选择原始文件。"))
        }
        return try await store.save(input) { db, saved in
            let key = saved.id.key.uuidString
            try Self.trackAnalysis(saved, requested: draft.requestFolderAnalysis, in: db)
            if let original = draft.original {
                let digest = saved.collectionKind == .folder ? nil : saved.values["assetHash"]
                try Self.store(original, owner: key, digest: digest, db: db)
            }
            let replaceImages = draft.postImages != nil || (draft.originalAddress != nil && draft.originalAddress != saved.values["url"])
            if replaceImages {
                try db.execute(sql: "DELETE FROM bookmarks_post_images WHERE owner = ?", arguments: [key])
                for (role, bytes) in draft.postImages ?? [:] where role != "media0" {
                    try db.execute(sql: "INSERT INTO bookmarks_post_images(owner, role, bytes) VALUES (?, ?, ?)",
                                   arguments: [key, role, bytes])
                }
            }
            if let preview = draft.preview {
                try db.execute(sql: "INSERT OR REPLACE INTO bookmarks_previews VALUES (?, ?)",
                               arguments: [key, preview.data])
            } else if replaceImages {
                try db.execute(sql: "DELETE FROM bookmarks_previews WHERE owner = ?", arguments: [key])
            }
        }
    }

    private static func store(_ original: CollectionOriginal, owner: String, digest: String?, db: Database) throws {
        let insert = try db.makeStatement(sql: "INSERT INTO bookmarks_originals VALUES (?, ?, ?)")
        let shared = try digest.flatMap { value in
            try String.fetchOne(db, sql: "SELECT original FROM bookmarks_file_links WHERE digest = ? LIMIT 1", arguments: [value])
        }
        // Verify every byte before reusing the other record's immutable attachment.
        let cursor = try shared.map { key in
            try Data.fetchCursor(db, sql: "SELECT bytes FROM bookmarks_originals WHERE owner = ? ORDER BY part", arguments: [key])
        }
        func append(_ data: Data, part: Int) throws {
            if let cursor {
                guard try cursor.next() == data else { throw WorkspaceError.conflict }
            } else {
                try insert.execute(arguments: [owner, part, data])
            }
        }
        let chunkSize = 1024 * 1024
        switch original {
        case .bytes(let bytes):
            if bytes.isEmpty { try append(bytes, part: 0) }
            for offset in stride(from: 0, to: bytes.count, by: chunkSize) {
                try Task.checkCancellation()
                let start = bytes.startIndex + offset
                let chunk = bytes[start..<min(start + chunkSize, bytes.endIndex)]
                try append(chunk, part: offset / chunkSize)
            }
        case .file(let url, let size, let modified):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var remaining = size
            var part = 0
            if size == 0 { try append(Data(), part: 0) }
            while remaining > 0 {
                try Task.checkCancellation()
                guard let chunk = try handle.read(upToCount: min(remaining, chunkSize)), !chunk.isEmpty else {
                    throw WorkspaceError.conflict
                }
                try append(chunk, part: part)
                remaining -= chunk.count
                part += 1
            }
            let fresh = URL(fileURLWithPath: url.path)
            let info = try fresh.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == size,
                  info.contentModificationDate == modified else { throw WorkspaceError.conflict }
        }
        if let cursor, try cursor.next() != nil { throw WorkspaceError.conflict }
        if let digest {
            try db.execute(sql: "INSERT INTO bookmarks_file_links(record, original, digest) VALUES (?, ?, ?)",
                           arguments: [owner, shared ?? owner, digest])
        }
    }

    func preview(for id: RecordID) async throws -> Data? {
        guard id.feature == CollectionName.bookmarks.id else { throw WorkspaceError.unavailable }
        return try await storage.read { db in
            try Data.fetchOne(db, sql: """
                SELECT bytes FROM bookmarks_previews JOIN bookmarks ON id = owner
                WHERE owner = ? AND deletedAt IS NULL
                """, arguments: [id.key.uuidString])
        }
    }

    func folder(for id: RecordID) async throws -> URL {
        guard id.feature == CollectionName.bookmarks.id else { throw WorkspaceError.unavailable }
        let reference = try await storage.read { db in
            try Data.fetchOne(db, sql: """
                SELECT bytes FROM bookmarks_originals JOIN bookmarks ON id = owner
                WHERE owner = ? AND part = 0 AND deletedAt IS NULL
                AND json_extract(CAST(payload AS TEXT), '$.collectionKind') = ?
                """, arguments: [id.key.uuidString, CollectionKind.folder.rawValue])
        }
        guard let reference else { throw WorkspaceError.unavailable }
        var stale = false
        return try URL(resolvingBookmarkData: reference, options: [.withoutUI, .withoutMounting],
                       relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    func export(_ id: RecordID, to destination: URL) async throws {
        guard id.feature == CollectionName.bookmarks.id, destination.isFileURL else { throw WorkspaceError.unavailable }
        let manager = FileManager.default
        let temp = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: temp) }
        let file = temp.appending(path: "original")
        try Data().write(to: file)
        try await storage.read { db in
            let rows = try Data.fetchCursor(db, sql: """
                SELECT bytes FROM bookmarks
                LEFT JOIN bookmarks_file_links ON record = id
                JOIN bookmarks_originals ON owner = coalesce(original, id)
                WHERE id = ? AND deletedAt IS NULL AND json_extract(CAST(payload AS TEXT), '$.collectionKind') != ?
                ORDER BY part
                """, arguments: [id.key.uuidString, CollectionKind.folder.rawValue])
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            guard let first = try rows.next() else { throw WorkspaceError.unavailable }
            try output.write(contentsOf: first)
            while let data = try rows.next() {
                try Task.checkCancellation()
                try output.write(contentsOf: data)
            }
            try output.synchronize()
        }
        try Task.checkCancellation()
        if manager.fileExists(atPath: destination.path) {
            guard try destination.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw WorkspaceError.invalid(L10n.text("请选择文件保存位置。"))
            }
            _ = try manager.replaceItemAt(destination, withItemAt: file)
        } else {
            try manager.moveItem(at: file, to: destination)
        }
    }
}

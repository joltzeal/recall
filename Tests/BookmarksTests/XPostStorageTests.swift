import Foundation
import GRDB
import Testing
import RecallContracts
import RecallPlatform
import RecallBookmarks

@Test func xPostMigrationPreservesLegacyDuplicatesAndTheirNotes() async throws {
    try await checkMigration(through: 6, links: ["https://twitter.com/Lin/status/123?s=20", "https://x.com/i/status/123/photo/1"],
                             duplicate: "https://x.com/new/status/123")
}

@Test func xProfileMigrationPreservesLegacyDuplicatesAndTheirNotes() async throws {
    try await checkMigration(through: 7, links: ["https://twitter.com/Lin?s=20", "https://x.com/lin/"],
                             duplicate: "https://x.com/LIN")
}

private func checkMigration(through version: Int, links: [String], duplicate: String) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "test.sqlite")
    let migrations = Bookmarks.module.migrations
    let ids = links.map { _ in UUID() }
    do {
        let old = try Storage(file: file, migrations: Array(migrations.prefix(version)))
        try await old.write { db in
            for (index, url) in links.enumerated() {
                let fields = ["url": url, "annotation": "批注\(index)", "sourceText": "保留原文"]
                try db.execute(sql: """
                    INSERT INTO bookmarks(id, revision, title, summary, payload, updated, identity)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [ids[index].uuidString, 3, "旧收藏", url, try JSONEncoder().encode(fields), 10, url])
            }
        }
    }
    let storage = try Storage(file: file, migrations: migrations)
    let feature = try Bookmarks.module.make(Services(storage: storage))
    let w = try Workspace([feature])
    let match = try await w.list(feature.id, query: "保留原文")
    #expect(Set(match.map(\.id.key)) == Set(ids))
    for record in match {
        let index = try #require(ids.firstIndex(of: record.id.key))
        #expect(record.values["annotation"] == "批注\(index)" && record.values["url"] == links[index])
        #expect(record.revision == 3)
        _ = try await w.save(Draft(editing: record))
    }
    await #expect(throws: DuplicateBookmark.self) { try await w.save(feature.draft(text: duplicate)) }
}

@Test func xPostMultipleImagesRollBackWithSourceAndIndex() async throws {
    try await checkImageRollback(address: "https://x.com/a/status/1", role: "avatar")
}

@Test func xProfileImageFailureRollsBackBioAndIndex() async throws {
    try await checkImageRollback(address: "https://x.com/Lin", role: "banner")
}

private func checkImageRollback(address: String, role: String) async throws {
    let storage = try Storage(file: nil, migrations: Bookmarks.module.migrations)
    let feature = try Bookmarks.module.make(Services(storage: storage))
    let w = try Workspace([feature])
    let saved = try await w.save(feature.draft(text: address))
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TRIGGER reject_post BEFORE INSERT ON bookmarks_post_images
            BEGIN SELECT RAISE(ABORT, 'fixture'); END
            """)
    }
    var change = Draft(editing: saved)
    change.values["sourceText"] = "不应写入"
    change.postImages = [role: Data([1])]
    change.preview = CollectionPreview(data: Data([2]), aspect: 1)
    let input = change
    await #expect(throws: DatabaseError.self) { try await w.save(input) }
    #expect(try await w.list(feature.id, query: "") == [saved])
    #expect(try await w.list(feature.id, query: "不应写入").isEmpty)
    #expect(try await w.collectionReader?.preview(for: saved.id) == nil)
}

@Test func xPostConcurrentShareLinksDeduplicateByID() async throws {
    try await checkConcurrentSaves(["https://x.com/i/status/123", "https://twitter.com/lin/status/123?s=9", "https://x.com/Lin/status/123/video/1"])
}

@Test func xProfileConcurrentShareLinksDeduplicateByHandle() async throws {
    try await checkConcurrentSaves(["https://x.com/Lin", "https://twitter.com/lin?s=9", "https://mobile.x.com/LIN/"])
}

private func checkConcurrentSaves(_ links: [String]) async throws {
    let storage = try Storage(file: nil, migrations: Bookmarks.module.migrations)
    let feature = try Bookmarks.module.make(Services(storage: storage))
    let w = try Workspace([feature])
    let ids = try await withThrowingTaskGroup(of: RecordID.self) { group in
        for url in links {
            group.addTask {
                do { return try await w.save(feature.draft(text: url)).id }
                catch let error as DuplicateBookmark { return error.existing.id }
            }
        }
        var ids = Set<RecordID>()
        for try await id in group { ids.insert(id) }
        return ids
    }
    #expect(ids.count == 1)
    #expect(try await w.list(feature.id, query: "").count == 1)
}

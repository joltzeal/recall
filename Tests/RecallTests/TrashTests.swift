import Foundation
import GRDB
import RecallComposition
import RecallContracts
import RecallPlatform
import Testing

private func withTrashFile(_ body: (URL) async throws -> Void) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await body(dir.appending(path: "trash.sqlite"))
}

@Test func trashSurvivesRestartAndRestoresIndexesHistoryAndLinks() async throws {
    try await withTrashFile { file in
        let workspace = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [])
        let project = try await workspace.save(Draft(new: "projects", values: [
            "name": "梅花项目", "active": "1", "pinned": "1", "next": "查资料", "document": "初稿"
        ]))
        let task = try await workspace.save(Draft(new: "tasks", values: ["title": "梅花待办", "day": LocalDay.key()]))
        let original = try await workspace.save(Draft(new: "notes", values: [
            "body": "梅花笔记", "projectID": project.id.key.uuidString
        ]))
        var draft = Draft(editing: original)
        draft.image = Data([5, 4, 3])
        let note = try await workspace.save(draft)
        let imageID = try #require(note.imageID)
        let bookmark = try await workspace.save(Draft(new: "bookmarks", values: [
            "title": "梅花收藏", "url": "https://example.org/flower"
        ]))
        let rows = [project, task, note, bookmark]
        try await workspace.noteArchive?.setLink(note.id, task.id, enabled: true)
        #expect(try await workspace["inbox"]?.badgeCount?() == 2)
        #expect(try await workspace.search("梅花").count == 4)
        for row in rows {
            let items = try await workspace.moveToTrash([row])
            #expect(items.map(\.id) == [row.id])
            #expect(try await workspace.knowledge?.source(for: row.id, project: nil) == nil)
            let reader = try #require(workspace[row.id.feature]?.reader as? any RecordBatchReading)
            #expect(try await reader.records(keys: [row.id.key]).isEmpty)
            await #expect(throws: WorkspaceError.conflict) { try await workspace.save(Draft(editing: row)) }
            if row.id == project.id {
                #expect(try await workspace.search("梅花笔记") == [note])
                #expect(try await workspace.knowledge?.links(to: note.id, project: nil).map(\.id) == [task.id])
            }
        }
        let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
        let entries = try await reopened.trashContents()
        #expect(Set(entries.map(\.id)) == Set(rows.map(\.id)))
        #expect(try await reopened.recall("梅花").records.isEmpty)
        #expect(try await reopened.collaborationSources(matching: "梅花").isEmpty)
        for feature: FeatureID in ["board", "inbox", "plan", "today"] {
            #expect(try await reopened.list(feature, query: "").isEmpty)
        }
        #expect(try await reopened["inbox"]?.badgeCount?() == 0)
        #expect(try await reopened["tasks"]?.badgeCount?() == 0)
        for entry in entries {
            let before = try #require(rows.first { $0.id == entry.id })
            let restored = try #require(try await reopened.restoreFromTrash([entry]).first)
            #expect(restored.id == before.id)
            #expect(restored.values == before.values)
            #expect(restored.revision == before.revision + 2)
            await #expect(throws: WorkspaceError.conflict) { try await workspace.restoreFromTrash([entry]) }
            await #expect(throws: WorkspaceError.conflict) { try await workspace.moveToTrash([before]) }
        }
        #expect(try await workspace.trashContents().isEmpty)
        #expect(try await workspace.search("梅花").count == 4)
        #expect(try await workspace.collaborationSources(matching: "梅花").count == 4)
        #expect(try await workspace["inbox"]?.badgeCount?() == 2)
        #expect(try await workspace["tasks"]?.badgeCount?() == 1)
        let archive = try #require(workspace.noteArchive)
        #expect(try await archive.image(for: note.id, key: imageID) == draft.image)
        #expect(try await archive.revisions(for: note.id, before: 20, limit: 10) == [original])
        let engine = try #require(workspace.knowledge)
        #expect(Set(try await engine.links(to: note.id, project: nil).map(\.id)) == [project.id, task.id])
        let reader = try #require(workspace["projects"]?.reader as? any ProjectDocumentReading)
        #expect(try await reader.history(for: project.id, limit: 10).count == 1)
        #expect(try await reader.documents(for: project.id, before: 20, limit: 10).isEmpty)
    }
}

@Test func trashRollsBackWholeBatchOnConflictAndIndexFailure() async throws {
    try await withTrashFile { file in
        let workspace = try Composition.assemble(Composition.builtins, file: file)
        let other = try Composition.assemble(Composition.builtins, file: file)
        let first = try await workspace.save(workspace.capture("古城日记", kind: .notes))
        let second = try await workspace.save(workspace.capture("旧标题", kind: .notes))
        var edit = Draft(editing: second)
        edit.values["body"] = "古城漫步"
        let latest = try await other.save(edit)
        await #expect(throws: WorkspaceError.conflict) { try await workspace.moveToTrash([first, second]) }
        #expect(try await workspace.search("古城").count == 2)
        let queue = try DatabaseQueue(path: file.path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_trash BEFORE DELETE ON knowledge_documents
                BEGIN SELECT RAISE(ABORT,'failure'); END;
                """)
        }
        await #expect(throws: DatabaseError.self) { try await workspace.moveToTrash([first]) }
        #expect(try await workspace.trashContents().isEmpty)
        #expect(try await workspace.collaborationSources(matching: "古城").count == 2)
        try await queue.write { db in try db.execute(sql: "DROP TRIGGER reject_trash") }
        let batch = try await workspace.moveToTrash([first, latest])
        #expect(try await workspace.search("古城").isEmpty)
        #expect(try await other.restoreFromTrash(batch).count == 2)
        #expect(try await workspace.search("古城").count == 2)
    }
}

@Test func trashAllowsRecaptureAndRejectsConflictingRestore() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, providers: [])
    let link = "https://example.org/spring"
    let original = try await workspace.save(workspace.quickDraft("春天\n" + link))
    let entries = try await workspace.moveToTrash([original])
    let replacement = try await workspace.save(workspace.quickDraft(link))
    await #expect(throws: WorkspaceError.self) { try await workspace.restoreFromTrash(entries) }
    #expect(try await workspace.trashContents() == entries)
    #expect(try await workspace.list("bookmarks", query: "") == [replacement])
    try await workspace.moveToTrash([replacement])
    #expect(try await workspace.restoreFromTrash(entries).first?.values == original.values)
}

@Test func trashUpgradesExistingBookmarksAndSkipsPendingReads() async throws {
    try await withTrashFile { file in
        let old = try Storage(file: file, migrations: Array(CollectionName.bookmarks.migrations.prefix(3)))
        let key = UUID()
        let url = "https://example.org/sea"
        let payload = try JSONEncoder().encode(["url": url, "fetchPending": url])
        try await old.write { db in
            try db.execute(sql: "INSERT INTO bookmarks VALUES (?, 1, ?, ?, ?, 1, ?)",
                           arguments: [key.uuidString, "旧库收藏", url, payload, CapturedLink.identity(url)])
        }
        let workspace = try Composition.assemble(Composition.builtins, file: file)
        let reader = try #require(workspace["bookmarks"]?.reader as? any PendingSourceReading)
        let record = try #require(try await reader.pendingSources().first)
        let entries = try await workspace.moveToTrash([record])
        #expect(try await reader.pendingSources().isEmpty)
        #expect(try await workspace.collaborationSources(matching: "旧库收藏").isEmpty)
        #expect(try await workspace.restoreFromTrash(entries).first?.id.key == key)
        #expect(try await workspace.search("旧库收藏").first?.id.key == key)
    }
}

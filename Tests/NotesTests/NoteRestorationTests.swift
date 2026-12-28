import Foundation
import GRDB
import RecallContracts
import RecallNotes
import RecallPlatform
import Testing

private actor SummaryService: TextGeneration {
    private(set) var calls = 0

    func generate(_ text: String) async throws -> String {
        calls += 1
        #expect(text.contains("早期正文"))
        #expect(!text.contains("内部标签"))
        return "第五版独立摘要\r\n保留换行"
    }
}

private actor InsightService: TextGeneration {
    private(set) var calls = 0

    func generate(_ text: String) async throws -> String {
        calls += 1
        return #"{"summary":"整理结论","keywords":["派生检索词"],"question":"继续追问？"}"#
    }
}

@Test(arguments: ["body", "summary", "pinned"])
func restoringPreservesIndependentSummaryAndInvalidatesOnlyStaleInsights(field: String) async throws {
    let service = InsightService()
    let workspace = try indexedNotesWorkspace(Storage(file: nil, migrations: Notes.module.migrations), ai: service)
    let archive = try #require(workspace.noteArchive)
    let summary = "  独立摘要\r\n保留空白  "
    let original = try await workspace.save(Draft(new: "notes", values: [
        "body": "历史正文", "summary": summary, "pinned": "0"
    ]))
    let organized = try await workspace.organize(original)
    #expect(organized.values["insight"] == "整理结论")
    #expect(organized.values["insightTags"] == "派生检索词")
    #expect(organized.values["followUp"] == "继续追问？")
    var edit = Draft(editing: organized)
    edit.values[field] = field == "pinned" ? "1" : "修改后的内容"
    let current = try await workspace.save(edit)
    let history = try await archive.revisions(for: current.id, before: current.revision, limit: 1)
    let snapshot = try #require(history.first)
    #expect(snapshot == organized)
    let draft = try current.restoring(snapshot)
    #expect(draft.values == organized.values)
    let restored = try await workspace.save(draft)
    #expect(restored.values["summary"] == summary)
    #expect(restored.values["body"] == "历史正文")
    let metadataOnly = field == "pinned"
    for key in ["insight", "insightTags", "followUp"] {
        let expected = metadataOnly ? organized.values[key] : nil
        #expect(current.values[key] == expected)
        #expect(restored.values[key] == expected)
    }
    #expect(try await workspace.search("独立摘要") == [restored])
    #expect(try await workspace.search("派生检索词") == (metadataOnly ? [restored] : []))
    #expect(await service.calls == 1)
}

private func saveVersions(in workspace: Workspace, source: RecordID) async throws -> (WorkspaceRecord, WorkspaceRecord) {
    var draft = Draft(new: "notes")
    for number in 1...4 {
        draft.values["body"] = "草稿第\(number)版"
        draft = Draft(editing: try await workspace.save(draft))
    }
    draft.values = [
        "title": "  原始标题  ", "body": "  早期正文 👩‍💻\r\n第二行  \r\n",
        "tags": "#内部标签，API api", "kind": "article", "pinned": "1",
        "projectID": UUID().uuidString, "sources": source.key.uuidString
    ]
    draft.image = Data([5, 50])
    let action = try #require(workspace.feature(.notes)?.writing)
    let service = try #require(workspace.ai)
    let summary = try await action.generate(using: service, values: draft.values, includeReference: false)
    draft.values[action.output] = summary
    let fifth = try await workspace.save(draft)

    var current = fifth
    for number in 6...8 {
        var edit = Draft(editing: current)
        edit.values = ["body": "近期正文第\(number)版", "kind": "quick", "summary": "近期摘要", "pinned": "0"]
        if number == 8 { edit.image = Data([8, 80]) }
        current = try await workspace.save(edit)
    }
    return (fifth, current)
}

@Test func restoreFifthVersionOnEighthOnlyCommitsOnExplicitSave() async throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let service = SummaryService()
    let storage = try Storage(file: file, migrations: Notes.module.migrations)
    let workspace = try indexedNotesWorkspace(storage, ai: service)
    let archive = try #require(workspace.noteArchive)
    let source = try await workspace.save(Draft(new: "notes", values: ["body": "原始材料"]))
    let manual = try await workspace.save(Draft(new: "notes", values: ["body": "手动关联材料"]))
    let (fifth, eighth) = try await saveVersions(in: workspace, source: source.id)
    let id = eighth.id
    try await archive.setLink(id, manual.id, enabled: true)
    let page = try await archive.revisions(for: id, before: 6, limit: 1)
    let previous = try #require(page.first)
    #expect(previous == fifth && previous.revision == 5)
    #expect(previous.values["summary"] == "第五版独立摘要\r\n保留换行")
    #expect(previous.subtitle == "早期正文 👩‍💻")
    #expect(previous.tags == ["内部标签", "API"])
    let oldImage = try #require(previous.imageID)
    let currentImage = try #require(eighth.imageID)
    #expect(oldImage != currentImage)

    let restore = try eighth.restoring(previous)
    #expect(throws: WorkspaceError.conflict) { try eighth.restoring(source) }
    #expect(throws: WorkspaceError.conflict) { try eighth.restoring(eighth) }
    #expect(restore.id == id && restore.expectedRevision == 8)
    #expect(restore.values == fifth.values && restore.image == nil)
    #expect(try await workspace.search("近期正文") == [eighth])
    #expect(try await workspace.search("早期正文").isEmpty)
    let history = try await archive.revisions(for: id, before: .max, limit: 10)
    #expect(history.map(\.revision) == [7, 6, 5, 4, 3, 2, 1])

    // Source edges are written after the full-text replacement, inside the same transaction.
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TEMP TRIGGER notes_reject_source BEFORE INSERT ON knowledge_edges
            BEGIN SELECT RAISE(ABORT, 'synthetic index failure'); END
            """)
    }
    await #expect(throws: DatabaseError.self) { try await workspace.save(restore) }
    #expect(try await workspace.search("近期摘要") == [eighth])
    #expect(try await workspace.collaborationSources(matching: "第五版独立摘要").isEmpty)
    #expect(try await archive.revisions(for: id, before: .max, limit: 10) == history)
    #expect(try await archive.related(to: id) == [manual.id])
    #expect(try await archive.image(for: id, key: currentImage) == Data([8, 80]))
    try await storage.write { db in try db.execute(sql: "DROP TRIGGER notes_reject_source") }

    let ninth = try await workspace.save(restore)
    #expect(ninth.id == id && ninth.revision == 9)
    #expect(ninth.values == fifth.values)
    #expect(ninth.title == fifth.title && ninth.subtitle == fifth.subtitle)
    #expect(ninth.imageID == oldImage && ninth.noteSources == [source.id])
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(restore) }
    #expect(await service.calls == 1)

    let reopened = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    let reader = try #require(reopened.noteArchive)
    #expect(try await reader.revisions(for: id, before: .max, limit: 10) == [eighth] + history)
    #expect(try await reader.image(for: id, key: oldImage) == Data([5, 50]))
    #expect(try await reader.image(for: id, key: currentImage) == Data([8, 80]))
    #expect(try await reader.related(to: manual.id) == [id])
    let index = try #require(reopened.knowledge)
    let links = try await index.links(to: id, project: nil)
    #expect(links.first { $0.id == source.id }?.relation == .source)
    #expect(links.first { $0.id == manual.id }?.relation == .manual)
    #expect(try await reopened.search("第五版独立摘要") == [ninth])
    #expect(try await reopened.search("早期正文") == [ninth])
    #expect(try await reopened.search("近期正文").isEmpty)
}

private func competingSave(_ draft: Draft, in workspace: Workspace) async throws -> WorkspaceRecord? {
    do {
        return try await workspace.save(draft)
    } catch WorkspaceError.conflict {
        return nil
    }
}

@Test func concurrentRestoreAndEditCommitExactlyOneRevision() async throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let first = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    let second = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    let original = try await first.save(Draft(new: "notes", values: ["body": "历史内容"]))
    var edit = Draft(editing: original)
    edit.values["body"] = "共同基线"
    let current = try await first.save(edit)
    let snapshot = try #require(try await second.search("共同基线").first)
    var replacement = Draft(editing: snapshot)
    replacement.values["body"] = "并发修改"
    replacement.image = Data([1, 2, 3])
    let restore = try current.restoring(original)
    async let restoring = competingSave(restore, in: first)
    async let editing = competingSave(replacement, in: second)
    let winners = try await [restoring, editing].compactMap { $0 }
    #expect(winners.count == 1)
    let saved = try #require(winners.first)
    #expect(saved.revision == 3)
    let winner = saved.imageID == nil ? "历史内容" : "并发修改"
    let loser = saved.imageID == nil ? "并发修改" : "历史内容"
    #expect(try await first.search(winner) == [saved])
    #expect(try await second.search(loser).isEmpty)
    let archive = try #require(second.noteArchive)
    #expect(try await archive.revisions(for: saved.id, before: .max, limit: 5) == [current, original])
}

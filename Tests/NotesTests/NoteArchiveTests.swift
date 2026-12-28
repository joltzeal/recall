import Foundation
import Testing
import GRDB
import RecallContracts
import RecallPlatform
import RecallNotes

func indexedNotesWorkspace(_ storage: Storage, ai: (any TextGeneration)? = nil) throws -> Workspace {
    let notes = try Notes.module.make(Services(storage: storage, ai: ai))
    let index = LocalKnowledge(storage: storage, features: [notes], embedding: nil, adapters: [])
    return try Workspace([notes], ai: ai, knowledge: index)
}

@Test func invalidNoteMetadataRollsBackCreationAndUpdates() async throws {
    let workspace = try indexedNotesWorkspace(Storage(file: nil, migrations: Notes.module.migrations))
    let archive = try #require(workspace.noteArchive)
    let source = try await workspace.save(Draft(new: "notes", values: ["body": "来源原文"]))
    let key = source.id.key.uuidString.lowercased()
    let original = try await workspace.save(Draft(new: "notes", values: [
        "body": "有效笔记", "pinned": "0", "sources": key
    ]))
    #expect(original.noteSources == [source.id])
    for (field, value) in [("pinned", "2"), ("sources", "bad"), ("sources", "\(key),bad"),
                           ("sources", "\(key),"), ("sources", "\(key),\(source.id.key.uuidString)")] {
        let create = Draft(new: "notes", values: ["body": "未提交内容", field: value])
        var update = Draft(editing: original)
        update.values[field] = value
        update.values["body"] = "未提交内容"
        for draft in [create, update] {
            let message = field == "pinned" ? L10n.text("置顶状态无效。") : L10n.text("来源笔记标识无效。")
            await #expect(throws: WorkspaceError.invalid(message)) { try await workspace.save(draft) }
        }
    }
    var cycle = Draft(editing: original)
    cycle.values["sources"] = original.id.key.uuidString
    await #expect(throws: WorkspaceError.self) { try await workspace.save(cycle) }
    #expect(try await workspace.search("未提交内容").isEmpty)
    #expect(try await workspace.search("有效笔记") == [original])
    #expect(try await archive.revisions(for: original.id, before: .max, limit: 1).isEmpty)
}

@Test func legacyMalformedMetadataSurvivesEditsUntilExplicitlyCorrected() async throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let old = try Storage(file: file, migrations: CollectionName.notes.migrations)
    let legacy = try await DocumentStore(.notes, storage: old) { _ in ("旧笔记", "") }
        .save(Draft(new: "notes", values: ["body": "旧笔记", "pinned": "2", "sources": "bad"]))
    let workspace = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    let previous = try #require(try await workspace.search("旧笔记").first)
    #expect(previous == legacy && !previous.pinned && previous.noteSources.isEmpty)
    var edit = Draft(editing: previous)
    edit.values["body"] = "升级后正文"
    let saved = try await workspace.save(edit)
    #expect(saved.values == edit.values)
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(edit) }
    var fix = Draft(editing: saved)
    fix.values["sources"] = "also-bad"
    await #expect(throws: WorkspaceError.self) { try await workspace.save(fix) }
    fix.values["sources"] = nil
    let partial = try await workspace.save(fix)
    #expect(partial.values["pinned"] == "2" && partial.values["sources"] == nil)
    var pin = Draft(editing: partial)
    pin.values["pinned"] = "1"
    let repaired = try await workspace.save(pin)
    #expect(repaired.pinned)
    let reopened = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    #expect(try await reopened.search("升级后正文") == [repaired])
    let archive = try #require(reopened.noteArchive)
    #expect(try await archive.revisions(for: legacy.id, before: .max, limit: 5) == [partial, saved, legacy])
}

@Test func upgradeHistoryAndImagesSurviveRestoreAndRestart() async throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let old = try Storage(file: file, migrations: CollectionName.notes.migrations)
    let original = try await DocumentStore(.notes, storage: old) { _ in ("标题", "") }
        .save(Draft(new: "notes", values: ["body": "升级前正文", "summary": "摘要"]))
    let workspace = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    #expect(try await workspace.search("升级前正文") == [original])
    let archive = try #require(workspace.noteArchive)
    var edit = Draft(editing: original)
    edit.image = Data([10, 20, 30])
    edit.values["body"] = "已识别文字"
    let captured = try await workspace.save(edit)
    let key = try #require(captured.imageID)
    #expect(try await archive.image(for: captured.id, key: key) == edit.image)
    #expect(try await workspace.list("notes", query: "识别").first == captured)
    let oldRows = try await archive.revisions(for: captured.id, before: captured.revision, limit: 10)
    #expect(oldRows == [original])
    let restored = try await workspace.save(captured.restoring(original))
    #expect(restored.values == original.values)
    #expect(restored.revision == 3)
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(captured.restoring(original)) }
    let next = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    #expect(try await next.search("升级前正文") == [restored])
    #expect(try await next.search("识别").isEmpty)
    let reader = try #require(next.noteArchive)
    let page = try await reader.revisions(for: captured.id, before: restored.revision, limit: 1)
    #expect(page == [captured])
    let again = try await next.save(restored.restoring(captured))
    #expect(again.imageID == key)
    #expect(try await reader.image(for: again.id, key: key) == edit.image)
    #expect(try await reader.revisions(for: again.id, before: 4, limit: 10).map(\.revision) == [3, 2, 1])
}

@Test func imageOnlyDraftValidatesBytesAndReferenceBeforeCommit() async throws {
    let workspace = try indexedNotesWorkspace(Storage(file: nil, migrations: Notes.module.migrations))
    var draft = Draft(new: "notes", values: ["title": "  手写摘录  ", "body": " \t\r\n "])
    for size in [0, 20 * 1024 * 1024 + 1] {
        draft.image = Data(repeating: 1, count: size)
        await #expect(throws: WorkspaceError.invalid(L10n.text("请选择 20 MB 以内的截图。"))) {
            try await workspace.save(draft)
        }
    }
    draft.image = nil
    draft.values["imageID"] = "invalid"
    await #expect(throws: WorkspaceError.invalid(L10n.text("截图标识无效。"))) { try await workspace.save(draft) }
    #expect(try await workspace.list("notes", query: "").isEmpty)
    draft.image = Data([42])
    let saved = try await workspace.save(draft)
    #expect(saved.title == "手写摘录" && saved.subtitle.isEmpty)
    #expect(saved.values["body"] == draft.values["body"])
    #expect(saved.imageID != nil && saved.revision == 1)
}

@Test func failedAttachmentRollsBackSnapshotAndRecord() async throws {
    let storage = try Storage(file: nil, migrations: Notes.module.migrations)
    let workspace = try indexedNotesWorkspace(storage)
    let archive = try #require(workspace.noteArchive)
    var imageOnly = Draft(new: "notes")
    imageOnly.image = Data([1])
    let first = try await workspace.save(imageOnly)
    #expect(first.title == L10n.text("截图") && first.subtitle.isEmpty)
    let second = try await workspace.save(Draft(new: "notes", values: ["body": "独立记录"]))
    var bad = Draft(editing: second)
    bad.values["imageID"] = first.values["imageID"]
    bad.values["body"] = "未提交的图片文字"
    await #expect(throws: WorkspaceError.invalid(L10n.text("找不到此笔记的截图。"))) { try await workspace.save(bad) }
    #expect(try await archive.revisions(for: second.id, before: 5, limit: 2).isEmpty)
    #expect(try await workspace.list("notes", query: "独立").first == second)
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TEMP TRIGGER notes_reject_image AFTER INSERT ON notes_images
            BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END
            """)
    }
    bad.image = Data([5])
    await #expect(throws: DatabaseError.self) { try await workspace.save(bad) }
    #expect(try await archive.revisions(for: second.id, before: 5, limit: 2).isEmpty)
    #expect(try await workspace.search("独立记录") == [second])
    #expect(try await workspace.collaborationSources(matching: "未提交的图片文字").isEmpty)
    let count = try await storage.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM notes_images") }
    #expect(count == 1)
    try await storage.write { db in try db.execute(sql: "DROP TRIGGER notes_reject_image") }
    let saved = try await workspace.save(bad)
    let key = try #require(saved.imageID)
    #expect(saved.revision == 2 && key != first.imageID)
    #expect(try await archive.image(for: saved.id, key: key) == bad.image)
    #expect(try await archive.revisions(for: second.id, before: 3, limit: 2) == [second])
    #expect(try await workspace.search("未提交的图片文字") == [saved])
}

@Test func pastedFilesShareNoteTransactionsAndSurviveHistoryAndMerge() async throws {
    let storage = try Storage(file: nil, migrations: Notes.module.migrations)
    let workspace = try indexedNotesWorkspace(storage)
    let archive = try #require(workspace.noteArchive)
    let notes = try #require(workspace.feature(.notes))
    let original = try await workspace.save(notes.draft(text: "原始记录"))
    let key = "AABBCCDDEEFF"
    let file = NoteFile(name: "会议资料.pdf", data: Data([1, 2, 3]))
    var edit = Draft(editing: original)
    edit.noteFiles[key] = .pasted(file)
    edit.noteFiles["000000000000"] = .pasted(file)
    edit.values["body"] = "[会议资料](recall-file:\(key))"
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TEMP TRIGGER notes_reject_file AFTER INSERT ON notes_files
            BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END
            """)
    }
    await #expect(throws: DatabaseError.self) { try await workspace.save(edit) }
    #expect(try await workspace.list(notes.id, query: "原始记录") == [original])
    #expect(try await workspace.list(notes.id, query: "会议资料").isEmpty)
    #expect(try await archive.revisions(for: original.id, before: .max, limit: 1).isEmpty)
    await #expect(throws: WorkspaceError.unavailable) { try await archive.file(for: original.id, key: key) }
    try await storage.write { db in try db.execute(sql: "DROP TRIGGER notes_reject_file") }
    let saved = try await workspace.save(edit)
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(edit) }
    await #expect(throws: WorkspaceError.unavailable) { try await archive.file(for: saved.id, key: "000000000000") }
    let other = try await workspace.save(notes.draft(text: "单独的笔记"))
    await #expect(throws: WorkspaceError.unavailable) { try await archive.file(for: other.id, key: key) }
    let compose = try #require(notes.compose)
    let merged = try await workspace.save(compose([saved, other]))
    #expect(try await archive.file(for: merged.id, key: key) == file)
    var remove = Draft(editing: saved)
    remove.values["body"] = "移除文件引用"
    let updated = try await workspace.save(remove)
    let restored = try await workspace.save(updated.restoring(saved))
    #expect(restored.values["body"] == saved.values["body"])
    #expect(try await archive.file(for: restored.id, key: key) == file)
}

@Test func markdownRoundTripAndInvalidInput() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let workspace = try indexedNotesWorkspace(Storage(file: nil, migrations: Notes.module.migrations))
    let feature = try #require(workspace.feature(.notes))
    let url = folder.appending(path: "草稿.MD")
    let body = "# 交接\r\n- [x] 完成\n- [ ] 继续\n\n| 状态 | 数量 |\n| --- | :---: |\n| 进行中 | 3 |\n~~~swift\n# foo\n~~~\n"
    try Data(body.utf8).write(to: url)
    let draft = try await MarkdownFile.read(url, feature: feature)
    let saved = try await workspace.save(draft)
    #expect(saved.noteKind == .article && saved.title == "草稿")
    #expect(MarkdownBlock.parse(body) == [
        .heading(1, "交接"), .task(true, "完成"), .task(false, "继续"),
        .table([["状态", "数量"], ["进行中", "3"]]), .code("swift", "# foo")
    ])
    let output = folder.appending(path: "out.md")
    try await MarkdownFile.write(saved, to: output)
    #expect(try Data(contentsOf: output) == Data(body.utf8))
    try Data([0xff, 0]).write(to: output)
    await #expect(throws: WorkspaceError.self) { try await MarkdownFile.read(output, feature: feature) }
    #expect(try await feature.reader.list(query: "") == [saved])
}

private struct Echo: TextGeneration {
    func generate(_ text: String) async throws -> String { text }
}

@Test func templatesSendOnlySelectedText() async throws {
    let workspace = try indexedNotesWorkspace(Storage(file: nil, migrations: Notes.module.migrations))
    let feature = try #require(workspace.feature(.notes))
    #expect(feature.templates.count == 5)
    let fields = ["title": "公开标题", "body": "选定资料", "tags": "私有标签", "summary": "私有摘要"]
    for template in feature.templates {
        let text = try await template.generate(using: Echo(), values: fields, includeReference: false)
        #expect(text.contains(template.label) && text.contains("公开标题") && text.contains("选定资料"))
        #expect(!text.contains("私有"))
        await #expect(throws: WorkspaceError.self) {
            try await template.generate(using: Echo(), values: [:], includeReference: false)
        }
    }
}

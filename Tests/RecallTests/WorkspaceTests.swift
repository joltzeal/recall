import Foundation
import GRDB
import RecallComposition
import RecallContracts
import RecallPlatform
import RecallProjects
import Testing

private func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "workspace.sqlite")
}

@Test func oldProjectDatabaseMigratesOnce() async throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let legacy = try Storage(file: url, migrations: [try #require(Projects.module.migrations.first)])
    let id = UUID()
    try await legacy.write { db in
        try db.execute(sql: """
            INSERT INTO projects VALUES (?, 3, '旧项目', '~/repo', 'swift run', 'agy', '迁移', '验收', 1, 1234)
            """, arguments: [id.uuidString])
        try db.execute(sql: "INSERT INTO projects_progress VALUES (?, 3, '迁移', '验收', 1234)",
                       arguments: [id.uuidString])
    }
    let workspace = try Composition.assemble(Composition.builtins, file: url)
    let rows = try await workspace.list("today", query: "旧项目")
    let project = try #require(rows.first)
    #expect(project.id.key == id)
    #expect(!project.pinned && project.active)
    #expect(project.tool == "agy")
    var edit = Draft(editing: project)
    edit.values["pinned"] = "1"
    #expect(project.values["document"] == "swift run")
    #expect(project.values["command"] == nil)
    #expect(try await workspace.list("projects", query: "swift run") == [project])
    let pinned = try await workspace.save(edit)
    #expect(pinned.pinned)
    #expect(pinned.updated == Date(timeIntervalSince1970: 1234))
    #expect(pinned.revision == 4)
    let restarted = try Composition.assemble(Composition.builtins, file: url)
    #expect(try await restarted.list("agents", query: "") == [pinned])
    let history = try await legacy.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM projects_progress") }
    #expect(history == 1)
}

@Test func capturesSurviveRestartAndRejectStaleDrafts() async throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let workspace = try Composition.assemble(Composition.builtins, file: url, providers: [])
    let body = "\n # 迁移记录  \n\n正文 100% 的 \"原文\"\n"
    let note = try await workspace.save(workspace.capture(body, kind: .notes))
    let link = try await workspace.save(workspace.capture(" https://example.org/help?q=1#start ", kind: .bookmarks))
    let task = try await workspace.save(workspace.capture("  测试关联  ", kind: .tasks))
    #expect(note.title == "# 迁移记录")
    #expect(note.values["body"] == body)
    #expect(link.title == "example.org")
    #expect(link.values["url"] == "https://example.org/help?q=1#start")
    #expect(task.title == "测试关联")
    let reopened = try Composition.assemble(Composition.builtins, file: url)
    for (term, row) in [("100%", note), ("\"原文\"", note), ("q=1#", link), ("关联", task)] {
        #expect(try await reopened.list("board", query: term) == [row])
    }
    for row in [note, link, task] {
        let draft = Draft(editing: row)
        let saved = try await reopened.save(draft)
        #expect(saved.revision == 2)
        await #expect(throws: WorkspaceError.conflict) { try await workspace.save(draft) }
    }
}

@Test func invalidInputsLeaveEmptyBoard() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    #expect(throws: WorkspaceError.self) { try workspace.capture("  \n", kind: .notes) }
    for address in ["file:///tmp/a", "javascript:alert(1)", "https://", "example.org"] {
        await #expect(throws: WorkspaceError.self) {
            try await workspace.save(workspace.capture(address, kind: .bookmarks))
        }
    }
    for fields in [["day": "2026-02-29"], ["day": "2026-2-01"], ["stage": "错误"], ["projectID": "abc"]] {
        var draft = try workspace.capture("校验", kind: .tasks)
        draft.values.merge(fields) { _, new in new }
        let invalid = draft
        await #expect(throws: WorkspaceError.self) { try await workspace.save(invalid) }
    }
    #expect(LocalDay.date("2024-02-29") != nil)
    #expect(try await workspace.list("board", query: "").isEmpty)
}

@Test func dayAndPlanKeepUnfinishedWorkVisible() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let tasks = try #require(workspace.feature(.tasks))
    let projects = try #require(workspace.feature(.projects))
    let active = try await workspace.save(projects.draft(text: "Recall"))
    _ = try await workspace.save(Draft(new: projects.id, values: ["name": "暂停"]))
    let undated = try await workspace.save(tasks.draft(text: "未安排", day: ""))
    let future = try await workspace.save(tasks.draft(text: "后续", day: "2099-01-01"))
    let current = try await workspace.save(tasks.draft(text: "今天"))
    let past = try await workspace.save(tasks.draft(text: "逾期", day: "2001-01-01"))
    #expect(try await workspace.list("plan", query: "") == [past, current, future, undated])
    #expect(try await workspace.list("today", query: "") == [past, current, active])
    let review = try await workspace.save(current.changingStage(to: .review))
    let done = try await workspace.save(review.changingStage(to: .completed))
    #expect(done.values["done"] == "1")
    _ = try await workspace.save(past.changingStage(to: .completed))
    #expect(try await workspace.list("today", query: "") == [done, active])
    #expect(try await workspace.list("plan", query: "") == [future, undated])
    let restored = try await workspace.save(done.changingStage(to: .waiting))
    #expect(restored.values["done"] == "0")
    #expect(try await workspace.list("today", query: "") == [restored, active])
}

@Test func inboxEditsRouteToOriginalOwners() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, providers: [])
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "工作台"]))
    let task = try await workspace.save(workspace.capture("整理", kind: .tasks))
    _ = try await workspace.save(task.changingStage(to: .completed))
    _ = try await workspace.save(workspace.capture("记录", kind: .notes))
    _ = try await workspace.save(workspace.capture("https://example.org", kind: .bookmarks))
    let inbox = try await workspace.list("inbox", query: "")
    #expect(try await workspace["inbox"]?.badgeCount?() == 2)
    #expect(try await workspace["tasks"]?.badgeCount?() == 0)
    #expect(inbox.map(\.id.feature) == ["notes", "bookmarks"])
    for row in inbox {
        var edit = Draft(editing: row)
        edit.values["projectID"] = project.id.key.uuidString
        let saved = try await workspace.save(edit)
        #expect(saved.id == row.id)
        #expect(try await workspace.list(row.id.feature, query: "") == [saved])
    }
    #expect(try await workspace.list("inbox", query: "").isEmpty)
    #expect(try await workspace["inbox"]?.badgeCount?() == 0)
    #expect(try await workspace.list("board", query: "").count == 4)
}

@Test func searchCombinesProjectTypeAndChineseText() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let first = try await workspace.save(Draft(new: "projects", values: ["name": "交接"]))
    let second = try await workspace.save(Draft(new: "projects", values: ["name": "交接"]))
    let note = try await workspace.save(Draft(new: "notes", values: [
        "body": "进度", "summary": "交接记录", "projectID": first.id.key.uuidString
    ]))
    let other = try await workspace.save(Draft(new: "notes", values: [
        "body": "交接记录", "projectID": second.id.key.uuidString
    ]))
    let task = try await workspace.save(workspace.capture("交接待办", kind: .tasks))
    let done = try await workspace.save(task.changingStage(to: .completed))
    let scope = SearchProject.project(first.id.key)
    #expect(try await workspace.search(" 交接\n", project: scope) == [first, note])
    #expect(try await workspace.search("交接", type: "notes", project: scope) == [note])
    #expect(try await workspace.search("交接", type: "projects", project: scope) == [first])
    #expect(try await workspace.search("", project: .project(second.id.key)) == [second, other])
    #expect(try await workspace.search("  ", type: "notes", project: scope) == [note])
    #expect(try await workspace.search("交接", project: .unassigned) == [done])
    #expect(try await workspace.search("", type: "projects", project: .unassigned).isEmpty)
    #expect(try await workspace.search("交接", type: "bookmarks").isEmpty)
    let all = try await workspace.list("board", query: "")
    #expect(try await workspace.search("") == all)
    await #expect(throws: WorkspaceError.unavailable) { try await workspace.search("", type: "inbox") }
}

@Test func assignmentRetriesOnlyConflictsUsingFreshInboxValues() async throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let workspace = try Composition.assemble(Composition.builtins, file: url, providers: [])
    let second = try Composition.assemble(Composition.builtins, file: url)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "工作台"]))
    let task = try await workspace.save(workspace.capture("联调", kind: .tasks))
    let note = try await workspace.save(workspace.capture("初稿", kind: .notes))
    let link = try await workspace.save(workspace.capture("https://example.org/ref", kind: .bookmarks))
    let untouched = try await workspace.save(workspace.capture("留待明天", kind: .tasks))
    var edit = Draft(editing: note)
    edit.values["body"] = "保留另一窗口的修改"
    let changed = try await second.save(edit)
    let failures = try await workspace.assignInbox([task, note, link, task], to: project.id.key)
    #expect(failures == [note.id: .conflict])
    #expect(try await workspace["inbox"]?.badgeCount?() == 2)
    let pending = try await workspace.list("inbox", query: "").filter { failures[$0.id] != nil }
    #expect(pending == [changed])
    #expect(try await workspace.assignInbox(pending, to: project.id.key).isEmpty)
    let reopened = try Composition.assemble(Composition.builtins, file: url)
    #expect(try await reopened.list("inbox", query: "") == [untouched])
    #expect(try await reopened["inbox"]?.badgeCount?() == 1)
    for original in [task, changed, link] {
        let results = try await reopened.search("", type: original.id.feature, project: .project(project.id.key))
        let row = try #require(results.first)
        #expect(row.id == original.id)
        #expect(row.revision == original.revision + 1)
        #expect(row.values == original.values.merging(["projectID": project.id.key.uuidString]) { _, new in new })
    }
}

@Test func failedAssignmentRollsBackNoteAndHistoryButKeepsSuccessfulTask() async throws {
    let url = temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let workspace = try Composition.assemble(Composition.builtins, file: url)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "测试"]))
    let note = try await workspace.save(workspace.capture("原稿", kind: .notes))
    let task = try await workspace.save(workspace.capture("待办", kind: .tasks))
    let storage = try Storage(file: url, migrations: Module.ordered(Composition.builtins).flatMap(\.migrations))
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TRIGGER notes_fail AFTER UPDATE ON notes
            BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END
            """)
    }
    let failures = try await workspace.assignInbox([note, task], to: project.id.key)
    #expect(failures == [note.id: .invalid(L10n.text("保存失败，请重试。"))])
    #expect(try await workspace.list("inbox", query: "") == [note])
    #expect(try await workspace["inbox"]?.badgeCount?() == 1)
    let archive = try #require(workspace.noteArchive)
    #expect(try await archive.revisions(for: note.id, before: 3, limit: 10).isEmpty)
    try await storage.write { db in try db.execute(sql: "DROP TRIGGER notes_fail") }
    #expect(try await workspace.assignInbox([note], to: project.id.key).isEmpty)
    #expect(try await archive.revisions(for: note.id, before: 3, limit: 10) == [note])
    #expect(try await workspace["inbox"]?.badgeCount?() == 0)
}

@Test func assignmentRejectsUnknownDestinationAndRecordsOutsideInbox() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "测试"]))
    let task = try await workspace.save(workspace.capture("归类", kind: .tasks))
    await #expect(throws: WorkspaceError.self) { try await workspace.assignInbox([task], to: UUID()) }
    #expect(try await workspace.list("inbox", query: "") == [task])
    let done = try await workspace.save(task.changingStage(to: .completed))
    let note = try await workspace.save(Draft(new: "notes", values: [
        "body": "已归类", "projectID": project.id.key.uuidString
    ]))
    let failures = try await workspace.assignInbox([done, project, note], to: project.id.key)
    #expect(Set(failures.keys) == [done.id, note.id, project.id])
    #expect(try await workspace.list("board", query: "") == [project, done, note])
}

@Test func offlineBackupRestoresAssignedNoteWithImageHistoryAndLinks() async throws {
    let folder = temporaryFile().deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: folder) }
    let original = folder.appending(path: "original")
    let restored = folder.appending(path: "restored")
    let bytes = Data([1, 2, 3])
    let project: WorkspaceRecord
    let note: WorkspaceRecord
    let task: WorkspaceRecord
    do {
        let workspace = try Composition.assemble(Composition.builtins, file: original.appending(path: "workspace.sqlite"))
        project = try await workspace.save(Draft(new: "projects", values: ["name": "工作台"]))
        task = try await workspace.save(workspace.capture("回访", kind: .tasks))
        var draft = try workspace.capture("截图识别结果", kind: .notes)
        draft.image = bytes
        note = try await workspace.save(draft)
        let archive = try #require(workspace.noteArchive)
        try await archive.setLink(task.id, note.id, enabled: true)
        #expect(try await workspace.assignInbox([note, task], to: project.id.key).isEmpty)
    }
    try FileManager.default.copyItem(at: original, to: restored)
    let reopened = try Composition.assemble(Composition.builtins, file: restored.appending(path: "workspace.sqlite"))
    let matches = try await reopened.search("识别", type: "notes", project: .project(project.id.key))
    let current = try #require(matches.first)
    #expect(current.id == note.id)
    #expect(try await reopened["inbox"]?.badgeCount?() == 0)
    let archive = try #require(reopened.noteArchive)
    let imageID = try #require(current.imageID)
    #expect(try await archive.image(for: current.id, key: imageID) == bytes)
    #expect(try await archive.related(to: current.id) == [task.id])
    #expect(try await archive.related(to: task.id) == [current.id])
    #expect(try await archive.revisions(for: current.id, before: current.revision, limit: 10) == [note])
}

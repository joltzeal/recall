import Foundation
import GRDB
import RecallComposition
import RecallContracts
import RecallPlatform
import RecallProjects
import Testing

@Test func projectDocumentUpgradeRestoreAndRestart() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "old.sqlite")
    let legacy = try Storage(file: file, migrations: Array(Projects.module.migrations.prefix(3)))
    let oldFeature = try Projects.module.make(Services(storage: legacy))
    let old = try Workspace([oldFeature])
    let original = try await old.save(Draft(new: "projects", values: [
        "name": "迁移", "document": "原始设计\r\n正文🙂", "last": "已联调"
    ]))
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let archive = try #require(workspace["projects"]?.reader as? any ProjectDocumentReading)
    #expect(try await workspace.search("原始设计") == [original])
    var draft = Draft(editing: original)
    draft.values["document"] = "新版方案"
    let changed = try await workspace.save(draft)
    var metadata = Draft(editing: changed)
    metadata.values["path"] = "/新目录"
    metadata.values["next"] = "补充回归"
    metadata.values["tool"] = "dsh"
    metadata.values["pinned"] = "1"
    let current = try await workspace.save(metadata)
    let versions = try await archive.documents(for: current.id, before: current.revision, limit: 10)
    #expect(versions.map(\.id) == [original.revision])
    let first = try #require(versions.first)
    #expect(first.text == "原始设计\r\n正文🙂")
    let other = try await workspace.save(Draft(new: "projects", values: ["name": "乙"]))
    #expect(try await archive.documents(for: other.id, before: 50, limit: 10).isEmpty)
    #expect(throws: WorkspaceError.conflict) { try first.restoring(in: other) }
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(first.restoring(in: changed)) }
    let restored = try await workspace.save(first.restoring(in: current))
    var expected = current.values
    expected["document"] = first.text
    #expect(restored.values == expected)
    #expect(restored.revision == current.revision + 1)
    let reopened = try Composition.assemble(Composition.builtins, file: file)
    let history = try #require(reopened["projects"]?.reader as? any ProjectDocumentReading)
    #expect(try await reopened.search("原始设计") == [restored])
    #expect(try await reopened.search("新版方案").isEmpty)
    #expect(try await history.history(for: current.id, limit: 10).map(\.id) == [current.revision, original.revision])
    let latest = try await history.documents(for: current.id, before: restored.revision, limit: 1)
    #expect(latest.map(\.text) == ["新版方案"])
    #expect(try await history.documents(for: current.id, before: current.revision, limit: 1) == versions)
}

@Test func projectHistoryRollsBackWithFailedProgressAndIndexes() async throws {
    let storage = try Storage(file: nil, migrations: Projects.module.migrations)
    let projects = try Projects.module.make(Services(storage: storage))
    let workspace = try Workspace([projects])
    let archive = try #require(projects.reader as? any ProjectDocumentReading)
    let first = try await workspace.save(Draft(new: "projects", values: ["name": "试验", "document": "第一份"]))
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TRIGGER fail_progress BEFORE INSERT ON projects_progress
            BEGIN SELECT RAISE(ABORT, 'synthetic'); END
            """)
    }
    var pending = Draft(editing: first)
    pending.values["document"] = "第二份"
    pending.values["next"] = "计划"
    let invalid = pending
    await #expect(throws: DatabaseError.self) { try await workspace.save(invalid) }
    #expect(try await workspace.search("第一份") == [first])
    #expect(try await workspace.search("第二份").isEmpty)
    #expect(try await archive.documents(for: first.id, before: 10, limit: 5).isEmpty)
    var clear = Draft(editing: first)
    clear.values["document"] = ""
    let empty = try await workspace.save(clear)
    let old = try await archive.documents(for: first.id, before: empty.revision, limit: 5)
    let restored = try await workspace.save(#require(old.first).restoring(in: empty))
    #expect(try await archive.documents(for: first.id, before: restored.revision, limit: 5).map(\.text) == ["", "第一份"])
}

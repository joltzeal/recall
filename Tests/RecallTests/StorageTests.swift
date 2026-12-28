import Foundation
import GRDB
import RecallContracts
import RecallComposition
import RecallPlatform
import RecallProjects
import Testing

private func withFile(_ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder.appending(path: "test.sqlite"))
}

@Test func migrationsAreAtomicAndRepeatable() async throws {
    try await withFile { url in
        let first = Migration("store.001") { db in try db.execute(sql: "CREATE TABLE sample(id INTEGER)") }
        let broken = Migration("store.002") { db in try db.execute(sql: "INSERT INTO missing VALUES (1)") }
        #expect(throws: DatabaseError.self) { try Storage(file: url, migrations: [first, broken]) }
        let storage = try Storage(file: url, migrations: [first])
        try await storage.write { db in try db.execute(sql: "INSERT INTO sample VALUES (7)") }
        let again = try Storage(file: url, migrations: [first])
        let value = try await again.read { db in try Int.fetchOne(db, sql: "SELECT id FROM sample") }
        #expect(value == 7)
        #expect(throws: WorkspaceError.self) { try Storage(file: url, migrations: []) }
        #expect(throws: WorkspaceError.self) { try Storage(file: url, migrations: [first, first]) }
    }
}

@Test func projectsSurviveRestart() async throws {
    try await withFile { url in
        let modules = [Projects.module]
        let store = try Composition.assemble(modules, file: url)
        let draft = Draft(new: "projects", values: ["name": "  Recall ", "path": "~/开发/recall",
            "command": "pnpm dev", "tool": "dsh", "next": "核对数据库迁移", "active": "1"])
        let saved = try await store.save(draft)
        #expect(saved.title == "Recall")
        let reopened = try Composition.assemble(modules, file: url)
        for term in ["recall", "数据库", "/开发/", "pnpm dev", "DSH", ""] {
            let results = try await reopened.list("projects", query: term)
            #expect(results == [saved])
        }
        for term in ["\"", "x' OR 1=1 --", "*", "%", "OR", " 😶 "] {
            let results = try await reopened.list("projects", query: term)
            #expect(results.isEmpty)
        }
        await #expect(throws: WorkspaceError.conflict) { try await store.save(draft) }
        var edit = Draft(editing: saved)
        edit.values["next"] = "测试导出"
        let newValue = try await reopened.save(edit)
        #expect(newValue.revision == 2)
        let old = try await store.list("projects", query: "数据库")
        #expect(old.isEmpty)
        let updated = try await store.list("projects", query: "导出")
        #expect(updated == [newValue])
    }
}

@Test func concurrentWritersAndHistory() async throws {
    try await withFile { url in
        let first = try Composition.assemble([Projects.module], file: url)
        let second = try Composition.assemble([Projects.module], file: url)
        let saved = try await first.save(Draft(new: "projects", values: ["name": "One", "last": "Draft"]))
        let count = try await withThrowingTaskGroup(of: Int.self) { group in
            for number in 0..<12 {
                group.addTask {
                    var edit = Draft(editing: saved)
                    edit.values["last"] = "Edit \(number)"
                    do {
                        _ = try await (number.isMultiple(of: 2) ? first : second).save(edit)
                        return 1
                    } catch WorkspaceError.conflict { return 0 }
                }
            }
            var successes = 0
            for try await value in group { successes += value }
            return successes
        }
        #expect(count == 1)
        let storage = try Storage(file: url, migrations: Projects.module.migrations)
        let history = try await storage.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM projects_progress") }
        #expect(history == 2)
    }
}

@Test func failedHistoryRollsBackProjectAndSearch() async throws {
    let storage = try Storage(file: nil, migrations: Projects.module.migrations)
    let feature = try Projects.module.make(Services(storage: storage))
    let workspace = try Workspace([feature])
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TRIGGER failure BEFORE INSERT ON projects_progress
            BEGIN SELECT RAISE(ABORT,'failed'); END
            """)
    }
    await #expect(throws: DatabaseError.self) {
        try await workspace.save(Draft(new: "projects", values: ["name": "Test", "next": "Fail"]))
    }
    let results = try await workspace.list("projects", query: "")
    #expect(results.isEmpty)
    let count = try await storage.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM projects_search") }
    #expect(count == 0)
}

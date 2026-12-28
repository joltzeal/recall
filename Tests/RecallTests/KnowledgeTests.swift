import Foundation
import GRDB
import RecallComposition
import RecallContracts
import RecallPlatform
import Testing

private func withKnowledgeFile(_ body: (URL) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(directory.appending(path: "storage.sqlite"))
}

@Test func knowledgeUpgradeReindexesChineseAndEditsAtomically() async throws {
    try await withKnowledgeFile { file in
        let legacy = try DatabaseQueue(path: file.path)
        let key = UUID()
        let body = "旧库记录 élan 来自网址 q=1# 🍂"
        let payload = try JSONEncoder().encode(["body": body])
        try await legacy.write { db in
            try db.execute(sql: """
                CREATE TABLE recall_schema(name TEXT PRIMARY KEY NOT NULL, applied_at TEXT DEFAULT CURRENT_TIMESTAMP);
                INSERT INTO recall_schema(name) VALUES ('notes.001');
                CREATE TABLE notes(id TEXT PRIMARY KEY, revision INTEGER, title TEXT, summary TEXT, payload BLOB, updated REAL);
                """)
            try db.execute(sql: "INSERT INTO notes VALUES (?,1,?,'',?,1234)", arguments: [key.uuidString, body, payload])
        }
        let workspace = try Composition.assemble(Composition.builtins, file: file)
        let id = RecordID("notes", key: key)
        for query in ["旧", "库记", "elan", "q=1#", "🍂"] {
            #expect(try await workspace.collaborationSources(matching: query).map(\.id) == [id])
            #expect(try await workspace.search(query).map(\.id) == [id])
        }
        let old = try #require(try await workspace.search("旧").first)
        var pending = Draft(editing: old)
        pending.values["body"] = "新版本"
        let next = pending
        try await legacy.write { db in
            try db.execute(sql: """
                CREATE TRIGGER knowledge_fail BEFORE UPDATE ON knowledge_documents
                BEGIN SELECT RAISE(ABORT,'synthetic failure'); END
                """)
        }
        await #expect(throws: DatabaseError.self) { try await workspace.save(next) }
        #expect(try await workspace.collaborationSources(matching: "新版本").isEmpty)
        #expect(try await workspace.search("旧") == [old])
        #expect(try await workspace.noteArchive?.revisions(for: id, before: 5, limit: 5).isEmpty == true)
        try await legacy.write { db in try db.execute(sql: "DROP TRIGGER knowledge_fail") }
        _ = try await workspace.save(next)
        let reopened = try Composition.assemble(Composition.builtins, file: file)
        #expect(try await reopened.collaborationSources(matching: "旧").isEmpty)
        #expect(try await reopened.collaborationSources(matching: "新版本").map(\.id) == [id])
        #expect(try await reopened.noteArchive?.revisions(for: id, before: 5, limit: 5).count == 1)
    }
}

@Test func knowledgeGraphTracksProvenanceAndReassignment() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let engine = try #require(workspace.knowledge)
    let archive = try #require(workspace.noteArchive)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "计划", "path": "/private/secret"]))
    let note = try await workspace.save(workspace.capture("原始材料", kind: .notes))
    let task = try await workspace.save(workspace.capture("日期确认", kind: .tasks))
    let derived = try await workspace.save(Draft(new: "notes", values: [
        "body": "独立内容", "sources": note.id.key.uuidString, "projectID": project.id.key.uuidString
    ]))
    try await archive.setLink(derived.id, task.id, enabled: true)
    let links = try await engine.links(to: derived.id, project: nil)
    #expect(Set(links.map(\.id)) == [note.id, project.id, task.id])
    #expect(links.first { $0.id == note.id }?.relation == .source)
    #expect(try await engine.links(to: note.id, project: nil).first?.incoming == true)
    #expect(try await workspace.collaborationSources(matching: "secret").isEmpty)
    let source = try #require(workspace.collaborationSource(for: derived))
    #expect(try await workspace.relatedSources(to: source).contains { $0.id == task.id })
    var edit = Draft(editing: derived)
    edit.values.removeValue(forKey: "projectID")
    edit.values.removeValue(forKey: "sources")
    _ = try await workspace.save(edit)
    try await archive.setLink(derived.id, task.id, enabled: false)
    #expect(try await engine.links(to: derived.id, project: nil).isEmpty)
    #expect(try await engine.links(to: project.id, project: nil).isEmpty)
}

@Test func memoryScopesRestartConflictAndDeletion() async throws {
    try await withKnowledgeFile { file in
        let workspace = try Composition.assemble(Composition.builtins, file: file)
        let engine = try #require(workspace.knowledge)
        let project = try await workspace.save(Draft(new: "projects", values: ["name": "文档"]))
        let origin = try await workspace.save(workspace.capture("参考材料", kind: .notes))
        let first = try await engine.save(KnowledgeItem(kind: .memory, origin: origin.id, project: project.id.key,
                                                       title: "偏好", text: "使用蓝色封面"))
        #expect(try await engine.items(project: nil).isEmpty)
        _ = try await workspace.save(workspace.capture("封面", kind: .notes))
        #expect(try await engine.searchItems("封面", project: nil, limit: 1).isEmpty)
        #expect(try await engine.searchItems("封面", project: project.id.key, limit: 1).map(\.id) == [first.source.id])
        #expect(try await workspace.collaborationSources(matching: "蓝色").isEmpty)
        let restarted = try Composition.assemble(Composition.builtins, file: file)
        let other = try #require(restarted.knowledge)
        let snapshot = try #require(try await other.items(project: project.id.key).first)
        #expect(snapshot.origin == origin.id)
        #expect(try await other.links(to: origin.id, project: project.id.key).first?.id == first.source.id)
        #expect(try await other.links(to: origin.id, project: nil).isEmpty)
        #expect(try await restarted.collaborationSources(matching: "蓝色", project: project.id.key).count == 1)
        var edit = snapshot
        edit.project = nil
        edit.text = "改为橙色封面"
        let second = try await other.save(edit)
        await #expect(throws: WorkspaceError.conflict) { try await engine.save(first) }
        await #expect(throws: WorkspaceError.conflict) { try await engine.remove(first) }
        #expect(try await workspace.collaborationSources(matching: "蓝色", project: project.id.key).isEmpty)
        #expect(try await workspace.collaborationSources(matching: "橙色").count == 1)
        try await engine.remove(second)
        #expect(try await restarted.collaborationSources(matching: "橙色").isEmpty)
        #expect(try await other.searchItems("橙色", project: nil, limit: 5).isEmpty)
        #expect(try await other.links(to: origin.id, project: project.id.key).isEmpty)
        await #expect(throws: WorkspaceError.conflict) { try await engine.save(second) }
    }
}

@Test func selectedExternalFileIsAPreviewUntilCommitted() async throws {
    try await withKnowledgeFile { file in
        let workspace = try Composition.assemble(Composition.builtins, file: file)
        let engine = try #require(workspace.knowledge)
        let adapter = try #require(engine.adapters.first)
        let url = file.deletingLastPathComponent().appending(path: "材料.md")
        try Data("外部参考".utf8).write(to: url)
        let pending = try await adapter.preview(url)
        #expect(pending.title == "材料.md")
        #expect(!pending.source.text.contains(url.deletingLastPathComponent().path))
        #expect(try await workspace.collaborationSources(matching: "外部参考").isEmpty)
        _ = try await engine.save(pending)
        try Data(repeating: 65, count: 1_048_577).write(to: url)
        await #expect(throws: WorkspaceError.self) { try await adapter.preview(url) }
        let symlink = url.deletingLastPathComponent().appending(path: "link.md")
        try Data("其他内容".utf8).write(to: url)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: url)
        await #expect(throws: WorkspaceError.self) { try await adapter.preview(symlink) }
        #expect(try await workspace.collaborationSources(matching: "外部参考").count == 1)
        #expect(try await workspace.collaborationSources(matching: "其他内容").isEmpty)
    }
}

private actor SampleEmbedding: LocalEmbedding {
    let version: String
    var calls = 0
    init(_ version: String) { self.version = version }
    func vector(for text: String) -> [Float]? {
        calls += 1
        return text.contains("飞机") || text.contains("航班") ? [0, 1] : [1, 0]
    }
}

@Test func mixedSearchCachesVectorsAndInvalidatesByRevisionAndModel() async throws {
    try await withKnowledgeFile { file in
        let embedding = SampleEmbedding("v1")
        let workspace = try Composition.assemble(Composition.builtins, file: file, embedding: embedding)
        let first = try await workspace.save(workspace.capture("航班时刻", kind: .notes))
        _ = try await workspace.save(workspace.capture("费用", kind: .tasks))
        #expect(try await workspace.collaborationSources(matching: "飞机").isEmpty)
        #expect(await embedding.calls == 0)
        #expect(try await workspace.collaborationSources(matching: "飞机", semantic: true).map(\.id) == [first.id])
        #expect(await embedding.calls == 3)
        #expect(try await workspace.collaborationSources(matching: "飞机 费用", semantic: true).count == 2)
        #expect(await embedding.calls == 4)
        var edit = Draft(editing: first)
        edit.values["body"] = "行李规定"
        _ = try await workspace.save(edit)
        #expect(try await workspace.collaborationSources(matching: "飞机", semantic: true).isEmpty)
        #expect(await embedding.calls == 6)
        let updated = SampleEmbedding("v2")
        let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: updated)
        #expect(try await reopened.collaborationSources(matching: "行李", semantic: true).count == 2)
        #expect(await updated.calls == 3)
    }
}

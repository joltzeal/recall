import Foundation
import Testing
import RecallContracts
import RecallPlatform
import RecallNotes

@Test func noteFoldersUpgradeRollbackAndReopen() async throws {
    let file = temporaryDatabase()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let old = try indexedNotesWorkspace(Storage(file: file, migrations: Array(Notes.module.migrations.dropLast())))
    let first = try await old.save(Draft(new: "notes", values: ["body": "中文资料\n第一份"]))
    let second = try await old.save(Draft(new: "notes", values: ["body": "中文资料\n第二份"]))
    let workspace = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    let archive = try #require(workspace.noteArchive)
    let folder = NoteFolder(name: "资料")
    let empty = NoteFolder(name: "待整理")
    _ = try await workspace.organizeNotes(.create(empty, []))
    var edited = Draft(editing: second)
    edited.values["body"] = "中文资料\n修订"
    let latest = try await workspace.save(edited)
    await #expect(throws: WorkspaceError.conflict) {
        try await workspace.organizeNotes(.create(folder, [first, second]))
    }
    #expect(try await workspace.noteFolders() == [empty])
    #expect(try await archive.revisions(for: first.id, before: .max, limit: 10).isEmpty)
    let rows = try await workspace.organizeNotes(.create(folder, [first, latest]))
    #expect(rows.allSatisfy { $0.noteFolderID == folder.id })
    #expect(try await archive.revisions(for: first.id, before: .max, limit: 10) == [first])
    let reopened = try indexedNotesWorkspace(Storage(file: file, migrations: Notes.module.migrations))
    #expect(try await reopened.noteFolders() == [folder, empty])
    let matches = try await reopened.search("中文资料")
    #expect(matches.count == 2 && matches.allSatisfy { $0.noteFolderID == folder.id })
    await #expect(throws: WorkspaceError.conflict) {
        try await reopened.organizeNotes(.dissolve(folder, [rows[0]]))
    }
    _ = try await reopened.organizeNotes(.rename(empty, "归档"))
    await #expect(throws: WorkspaceError.conflict) {
        try await reopened.organizeNotes(.move(rows[0], empty))
    }
    let renamed = try #require(try await reopened.noteFolders().first { $0.id == empty.id })
    #expect(renamed.name == "归档")
    _ = try await reopened.organizeNotes(.move(rows[0], renamed))
    _ = try await reopened.organizeNotes(.dissolve(folder, [rows[1]]))
    #expect(try await reopened.noteFolders() == [renamed])
    let final = try await reopened.search("中文资料")
    #expect(final.count == 2 && final.compactMap(\.noteFolderID) == [renamed.id])
}

@Test func noteFolderExportsSavedMarkdownAndLocalFilesWithoutOverwriting() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let workspace = try indexedNotesWorkspace(Storage(file: nil, migrations: Notes.module.migrations))
    let folder = NoteFolder(name: "资料")
    let key = "0123456789AB"
    let contents = Data("原件".utf8)
    var draft = Draft(new: "notes", values: ["title": "同名", "body": "![图](recall-file:\(key))"])
    draft.noteFiles[key] = .pasted(NoteFile(name: "../测试.png", data: contents))
    let first = try await workspace.save(draft)
    let second = try await workspace.save(Draft(new: "notes", values: ["title": "同名", "body": "第二篇"]))
    _ = try await workspace.organizeNotes(.create(folder, [first, second]))
    for name in ["资料", "资料 2"] {
        #expect(try await workspace.exportNoteFolder(folder, into: directory) == 2)
        let target = directory.appendingPathComponent(name)
        let bodies = try ["同名.md", "同名 2.md"].map { try String(contentsOf: target.appendingPathComponent($0), encoding: .utf8) }
        #expect(Set(bodies) == ["第二篇", "![图](assets/\(key).png)"])
        #expect(try Data(contentsOf: target.appendingPathComponent("assets/\(key).png")) == contents)
    }
    let broken = Draft(new: "notes", values: ["body": "[文件](recall-file:000000000000)", "noteFolderID": folder.id.uuidString])
    _ = try await workspace.save(broken)
    await #expect(throws: WorkspaceError.self) { try await workspace.exportNoteFolder(folder, into: directory) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
}

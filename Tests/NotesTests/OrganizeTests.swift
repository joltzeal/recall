import Foundation
import RecallContracts
import RecallNotes
import RecallPlatform
import Testing

@Test func composeImageOnlyNotesKeepsEverySourceAndOriginalImage() async throws {
    let workspace = try indexedNotesWorkspace(Storage(file: nil, migrations: Notes.module.migrations))
    let compose = try #require(workspace.feature(.notes)?.compose)
    let archive = try #require(workspace.noteArchive)
    var clip = Draft(new: "notes")
    clip.image = Data([1])
    let first = try await workspace.save(clip)
    var blank = Draft(new: "notes", values: ["body": "　\t\r\n", "title": "  ", "tags": "手绘"])
    blank.image = Data([2])
    let second = try await workspace.save(blank)
    var named = Draft(new: "notes", values: ["title": "  路线图  "])
    named.image = Data([3])
    let third = try await workspace.save(named)

    let screenshot = L10n.text("截图")
    let single = try compose([first])
    #expect(single.values["body"] == screenshot)
    let images = try compose([first, second])
    #expect(images.values["body"] == "\(screenshot)\n\n---\n\n\(screenshot)")
    let saved = try await workspace.save(images)
    #expect(saved.noteSources == [first.id, second.id])
    #expect(saved.tags == ["手绘"] && saved.imageID == nil)
    let text = try await workspace.save(Draft(new: "notes", values: ["body": "  说明\r\n原文 "]))
    let mixed = try await workspace.save(compose([first, third, text]))
    #expect(mixed.values["body"] == "\(screenshot)\n\n---\n\n路线图\n\n---\n\n  说明\r\n原文 ")
    #expect(mixed.noteSources == [first.id, third.id, text.id])
    #expect(try await workspace.search("路线图").contains(mixed))
    for (original, bytes) in [(first, clip.image), (second, blank.image), (third, named.image)] {
        let key = try #require(original.imageID)
        #expect(try await archive.image(for: original.id, key: key) == bytes)
        #expect(try await archive.revisions(for: original.id, before: .max, limit: 1).isEmpty)
    }
}

@Test func organizesNotesWithoutMutatingOriginals() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "notes.sqlite")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    func open() throws -> Workspace {
        let module = Notes.module
        let storage = try Storage(file: file, migrations: module.migrations)
        return try Workspace([module.make(Services(storage: storage))])
    }
    let workspace = try open()
    let notes = try #require(workspace.feature(.notes))
    let compose = try #require(notes.compose)
    let project = UUID()
    var first = notes.draft(text: "  甲\r\n补充", project: project)
    first.values["tags"] = "#联调，API api、＃联调"
    first.values["summary"] = "摘要"
    let a = try await workspace.save(first)
    #expect(a.tags == ["联调", "API"])
    #expect(a.noteKind == .quick)
    var second = notes.draft(text: "乙", project: project)
    second.values["tags"] = "回归 联调"
    second.values["title"] = "验收"
    let b = try await workspace.save(second)
    var combined = try compose([b, a])
    #expect(combined.expectedRevision == nil)
    #expect(combined.values["summary"] == nil)
    combined.values["pinned"] = "1"
    let saved = try await workspace.save(combined)
    let again = try open()
    let all = try await again.list("notes", query: "")
    #expect(all.count == 3)
    #expect(all.contains(a) && all.contains(b))
    let result = try #require(all.first { $0.id == saved.id })
    #expect(result.pinned && result.noteKind == .article)
    #expect(result.projectID == project)
    #expect(Set(result.noteSources) == [a.id, b.id])
    #expect(Set(result.tags) == ["联调", "API", "回归"])
    #expect(result.values["body"]?.contains("  甲\r\n补充") == true)
    #expect(result.values["body"]?.contains("验收\n\n乙") == true)
    #expect(try await again.list("notes", query: "联调").count == 3)
    _ = try await again.save(Draft(editing: result))
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(Draft(editing: saved)) }
}

@Test func oldNotesAndMixedProjectSelections() async throws {
    let module = Notes.module
    let storage = try Storage(file: nil, migrations: module.migrations)
    let notes = try module.make(Services(storage: storage))
    let workspace = try Workspace([notes])
    let compose = try #require(notes.compose)
    let old = try await workspace.save(Draft(new: notes.id, values: ["body": "旧记录"]))
    #expect(old.noteKind == .article && old.tags.isEmpty && old.noteSources.isEmpty)
    let fresh = try await workspace.save(notes.draft(text: "新记录", project: UUID()))
    #expect(try compose([old, fresh]).values["projectID"] == nil)
    #expect(throws: WorkspaceError.self) { try compose([]) }
    #expect(throws: WorkspaceError.self) { try compose([old, old]) }
    var invalid = Draft(editing: old)
    invalid.values["kind"] = "unknown"
    await #expect(throws: WorkspaceError.self) { try await workspace.save(invalid) }
    #expect(try await workspace.list("notes", query: "旧记录") == [old])
}

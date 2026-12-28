import Foundation
import Testing
import RecallComposition
import RecallContracts

@Test func linksResolveInBothDirectionsAndPersist() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "links.sqlite")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let workspace = try Composition.assemble(Composition.builtins, file: file, providers: [])
    let archive = try #require(workspace.noteArchive)
    let note = try await workspace.save(workspace.clippedDraft(text: " 记录\n"))
    #expect(note.values["body"] == " 记录\n")
    let bookmark = try await workspace.save(workspace.clippedDraft(text: " https://example.org/path "))
    #expect(bookmark.id.feature == "bookmarks")
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "应用"]))
    let task = try await workspace.save(workspace.capture("回访", kind: .tasks))
    for other in [bookmark, project, task] {
        try await archive.setLink(note.id, other.id, enabled: true)
        try await archive.setLink(other.id, note.id, enabled: true)
        #expect(try await archive.related(to: other.id) == [note.id])
    }
    let restarted = try Composition.assemble(Composition.builtins, file: file)
    let again = try #require(restarted.noteArchive)
    #expect(try await again.related(to: note.id) == [project.id, task.id, bookmark.id])
    try await again.setLink(project.id, note.id, enabled: false)
    #expect(try await archive.related(to: project.id).isEmpty)
    #expect(try await archive.related(to: note.id) == [task.id, bookmark.id])
    await #expect(throws: WorkspaceError.self) { try await again.setLink(note.id, note.id, enabled: true) }
    #expect(throws: WorkspaceError.self) { try workspace.clippedDraft(text: "\n") }
    let annotated = try workspace.clippedDraft(text: "https://example.org 文本")
    #expect(annotated.id.feature == "bookmarks")
    #expect(annotated.values["thought"] == "文本")
}

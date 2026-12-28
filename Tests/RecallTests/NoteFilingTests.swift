import Foundation
import Testing
import RecallContracts
import RecallComposition
@testable import RecallDesignSystem

@Test @MainActor func noteDropsKeepUnsavedBodyAndLinkTheWholeFolder() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let notes = try #require(workspace.feature(.notes))
    let projects = try #require(workspace.feature(.projects))
    let project = try await workspace.save(projects.draft(text: "演示项目"))
    let other = try await workspace.save(projects.draft(text: "另一个项目"))
    let first = try await workspace.save(notes.draft(text: "原始记录"))
    let second = try await workspace.save(notes.draft(text: "补充材料"))
    model.select(notes, grouped: false)
    await model.load(model.request)
    model.edit(first)
    let session = try #require(model.noteSession)
    session.draft.values["body"] = "未保存正文"

    func finishDrop() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while model.busy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.busy)
        await model.load(model.request)
    }

    let drag = NoteDrag(scope: model.noteDragScope, source: .note(first.id, first.revision))
    #expect(!model.dropNote(drag, onto: .note(first)))
    #expect(model.dropNote(drag, onto: .note(second)))
    try await finishDrop()
    let folder = try #require(model.noteFolders.first)
    #expect(model.rows.count == 2 && model.rows.allSatisfy { $0.noteFolderID == folder.id })
    #expect(!model.dropNote(drag, onto: .project(project.id.key)))
    let group = NoteDrag(scope: model.noteDragScope, source: .folder(folder.id, folder.revision))
    #expect(model.dropNote(group, onto: .project(project.id.key)))
    try await finishDrop()
    #expect(model.route.detail == nil && model.noteSession === session)
    #expect(model.noteFolders.first?.projectID == project.id.key)
    #expect(model.rows.allSatisfy { $0.projectID == project.id.key })
    let current = try #require(model.rows.first { $0.id == first.id })
    #expect(current.values["body"] == "原始记录")
    #expect(session.dirty && session.draft.values["body"] == "未保存正文")
    let single = NoteDrag(scope: model.noteDragScope, source: .note(current.id, current.revision))
    #expect(model.dropNote(single, onto: .project(other.id.key)))
    try await finishDrop()
    let saved = try #require(await session.save(in: workspace))
    #expect(saved.projectID == other.id.key && saved.noteFolderID == folder.id)
    #expect(saved.values["body"] == "未保存正文")
    model.finishNote(session, saved: saved)
    model.create(.notes, folder: model.noteFolders.first)
    let draft = try #require(model.noteSession)
    #expect(draft.draft.values["projectID"] == project.id.key.uuidString)
    draft.draft.values["body"] = "新成员"
    let new = try #require(await draft.save(in: workspace))
    #expect(new.noteFolderID == folder.id && new.projectID == project.id.key)
    let latest = try #require(model.noteFolders.first)
    await #expect(throws: WorkspaceError.conflict) {
        try await workspace.organizeNotes(.linkFolder(latest, model.rows, other.id.key))
    }
    await #expect(throws: WorkspaceError.self) {
        try await workspace.organizeNotes(.linkNote(saved, UUID()))
    }
    #expect(try await workspace.noteFolders() == [latest])
}

@Test @MainActor func noteDraftCanGroupWithSavedNoteWithoutSavingItsBody() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let notes = try #require(workspace.feature(.notes))
    let existing = try await workspace.save(notes.draft(text: "参考资料"))
    let model = Workbench(workspace)
    model.select(notes, grouped: false)
    await model.load(model.request)
    model.create(.notes)
    let session = try #require(model.noteSession)
    session.draft.values["body"] = "工作草稿"
    let drag = NoteDrag(scope: model.noteDragScope, source: .draft(session.draft.id))
    #expect(model.dropNote(drag, onto: .note(existing)))
    let deadline = ContinuousClock.now + .seconds(5)
    while model.busy && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!model.busy)
    let folder = try #require(try await workspace.noteFolders().first)
    let rows = try await notes.reader.list(query: "")
    #expect(rows.count == 1 && rows.first?.noteFolderID == folder.id)
    #expect(session.dirty && session.draft.expectedRevision == nil)
    let saved = try #require(await session.save(in: workspace))
    #expect(saved.noteFolderID == folder.id && saved.values["body"] == "工作草稿")
}

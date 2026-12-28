import Foundation
import Testing
import RecallContracts
import RecallComposition
@testable import RecallShell

@Test func progressSurvivesReconnectionAndRestart() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "resume.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let projects = try #require(workspace.feature(.projects))
    let reader = try #require(projects.reader as? any ProgressReading)
    let first = try await workspace.save(projects.draft(text: "项目甲"))
    let second = try await workspace.save(projects.draft(text: "项目乙"))
    let note = try await workspace.save(Draft(new: "notes", values: [
        "projectID": first.id.key.uuidString, "body": "归属验证"
    ]))
    #expect(try await reader.history(for: first.id, limit: 5).isEmpty)
    var edit = Draft(editing: first)
    edit.values["last"] = "完成部署"
    edit.values["next"] = "回归"
    let saved = try await workspace.save(edit)
    var other = Draft(editing: second)
    other.values["last"] = "联调"
    _ = try await workspace.save(other)
    var latest = Draft(editing: saved)
    latest.values["last"] = "回归通过"
    latest.values["next"] = "发布"
    let progress = try await workspace.save(latest)
    let stale = Draft(editing: saved)
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(stale) }
    var metadata = Draft(editing: progress)
    metadata.values["document"] = "项目上下文"
    metadata.values["pinned"] = "1"
    metadata.values["tool"] = "dsh"
    let updated = try await workspace.save(metadata)
    var relink = Draft(editing: updated)
    relink.values["path"] = "/Volumes/外接 SSD/项目甲"
    let linked = try await workspace.save(relink)
    #expect(linked.updated == updated.updated)
    #expect(linked.id == first.id)
    #expect(linked.values["document"] == "项目上下文")
    #expect(linked.pinned && linked.tool == "dsh")
    let reopened = try Composition.assemble(Composition.builtins, file: file)
    let history = try #require(reopened[projects.id]?.reader as? any ProgressReading)
    let rows = try await history.history(for: linked.id, limit: 10)
    #expect(rows.map(\.id) == [progress.revision, saved.revision])
    #expect(rows.map(\.last) == ["回归通过", "完成部署"])
    #expect(rows.map(\.next) == ["发布", "回归"])
    #expect(try await history.history(for: first.id, limit: 1) == Array(rows.prefix(1)))
    #expect(try await history.history(for: second.id, limit: 3).map(\.last) == ["联调"])
    await #expect(throws: WorkspaceError.unavailable) { try await history.history(for: note.id, limit: 1) }
    #expect(try await reopened.list("board", query: "外接 SSD") == [linked])
    #expect(try await reopened.list("notes", query: "") == [note])
}

@Test func folderCanBeRecheckedAfterMoving() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "外置 SSD 资料")
    let renamed = root.appending(path: "临时离线")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    #expect(try DirectoryAccess.resolve(url.path) == url.path)
    try FileManager.default.moveItem(at: url, to: renamed)
    #expect(throws: WorkspaceError.self) { try DirectoryAccess.resolve(url.path) }
    try FileManager.default.moveItem(at: renamed, to: url)
    #expect(try DirectoryAccess.resolve(url.path) == url.path)
    let text = url.appending(path: "README")
    try Data().write(to: text)
    for invalid in ["", "relative", "https://example.org", text.path, url.path + "\0"] {
        #expect(throws: WorkspaceError.self) { try DirectoryAccess.resolve(invalid) }
    }
}

@Test func reopeningOverdueTaskRestoresTodayAndKeepsBoardIdentity() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "甲", "active": "1"]))
    let tasks = try #require(workspace.feature(.tasks))
    let original = try await workspace.save(tasks.draft(text: "验收", project: project.id.key, day: "2000-12-31"))
    let done = try await workspace.save(original.changingStage(to: .completed))
    #expect(try await workspace.list("today", query: "").allSatisfy { $0.id != done.id })
    #expect(try await workspace.list("board", query: "").contains(done))
    let reopened = try await workspace.save(done.changingStage(to: .waiting))
    for feature: FeatureID in ["today", "board"] {
        let rows = try await workspace.list(feature, query: "").filter { $0.id == original.id }
        #expect(rows == [reopened])
        #expect(rows.first?.projectID == project.id.key)
    }
}

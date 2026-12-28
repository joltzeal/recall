import Foundation
import RecallContracts
import Testing
@testable import RecallComposition
@testable import RecallDesignSystem
@testable import RecallShell

private func projectFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "海岸 ' " + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test @MainActor func folderEntryOpensOriginalAndKeepsDistinctNestedProjects() async throws {
    let root = try projectFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    var launches = [ProjectApplication]()
    let model = Workbench(workspace, openProject: { path, target in
        #expect(path == root.path)
        launches.append(target)
    })
    await model.importProject(root)
    guard case .edit(let draft) = model.sheet else { Issue.record("缺少项目表单"); return }
    #expect(draft.values["name"] == root.lastPathComponent && draft.values["path"] == root.path)
    let first = try await workspace.save(draft)
    #expect(first.tool.isEmpty && launches.isEmpty)
    model.sheet = nil
    model.launch(.codex, at: root.path)
    for _ in 0..<100 where launches.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(launches == [.codex])
    let alias = root.appending(path: "别名")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
    await model.importProject(alias)
    #expect(model.route.detail == first.id && model.sheet == nil)
    await #expect(throws: WorkspaceError.self) {
        try await workspace.save(Draft(new: "projects", values: ["name": "重复", "path": alias.path]))
    }
    let nested = root.appending(path: "子项目")
    let other = root.appending(path: "素材")
    for url in [nested, other] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    var values = ["name": "剪辑", "path": nested.path]
    values.additionalRoots = [other.path]
    let second = try await workspace.save(Draft(new: "projects", values: values))
    #expect(try await workspace.project(at: nested.appending(path: "源文件").path) == second)
    #expect(try await workspace.project(at: other.path, exact: true) == second)
    #expect(try await workspace.project(at: root.path + "复制") == nil)
    await #expect(throws: WorkspaceError.self) {
        try await workspace.save(Draft(new: "projects", values: ["name": "占用", "path": other.path]))
    }
    #expect(try await workspace.search("素材").first == second)
    let script = DirectoryAccess.terminalScript(directory: root.path, binary: URL(fileURLWithPath: "/opt/bin/dsh"), recall: nil)
    #expect(script.contains("'\\''") && script.contains("exec '/opt/bin/dsh'"))
}

@Test func projectProfileSelectsLocalEvidenceAndPersistsTypedProperties() async throws {
    let root = try projectFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "test.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let owner = try #require(workspace.feature(.projects))
    let action = try #require(owner.templates.first)
    let nested = root.appending(path: "航拍")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data("内容禁止".utf8).write(to: nested.appending(path: "片段.mp4"))
    try Data("隐藏".utf8).write(to: root.appending(path: ".env"))
    try Data("原始素材".utf8).write(to: root.appending(path: "旅行.prproj"))
    try FileManager.default.createSymbolicLink(at: root.appending(path: "外部"), withDestinationURL: nested)
    var draft = owner.draft(text: "旅行")
    draft.values["goal"] = "我的交付目标"
    draft.values["path"] = root.path
    draft.values.projectProperties = [ProjectProperty(name: "平台", value: "手动修订")]
    var input = draft.values
    input["listing"] = "1"
    let simple = try await action.prepare(values: draft.values, includeReference: false)
    #expect(!simple.text.contains("旅行.prproj"))
    let request = try await action.prepare(values: input, includeReference: false)
    #expect(request.text.contains("航拍") && request.text.contains("旅行.prproj") && request.text.contains("我的交付目标"))
    for excluded in [root.path, "内容禁止", "原始素材", "片段.mp4", ".env", "外部", "手动修订"] {
        #expect(!request.text.contains(excluded))
    }
    let captions = nested.appending(path: "第一集.srt")
    try Data("片头第一幕".utf8).write(to: captions)
    input["briefFile"] = captions.path
    let preview = try await action.prepare(values: input, includeReference: false)
    #expect(preview.text.contains("片头第一幕") && !preview.text.contains(captions.path))
    input["briefFile"] = nested.appending(path: "片段.mp4").path
    let mediaInput = input
    await #expect(throws: WorkspaceError.self) { try await action.prepare(values: mediaInput, includeReference: false) }
    let readme = root.appending(path: "README.md")
    try Data("剪辑教程".utf8).write(to: readme)
    #expect(try await action.prepare(values: draft.values, includeReference: true).text.contains("剪辑教程"))
    #expect(try await owner.writing?.prepare(values: draft.values, includeReference: false).text.contains("我的交付目标") == true)
    let source = "AI · 一级目录"
    struct Generator: TextGeneration {
        let preview: String
        let answer: String
        func generate(_ text: String) async throws -> String {
            #expect(preview == text)
            return answer
        }
    }
    let generator = Generator(preview: request.text, answer: """
        {"kind":"短片","summary":"海岸旅行影片","tags":["海风"],"aliases":["逐浪"],
         "goal":"替换目标","properties":[{"name":"软件","value":"专业剪辑"},{"name":"平台","value":"自动覆盖"},
         {"name":"进度","value":"未知","kind":"数字"},{"name":"隐藏路径","value":"/tmp","kind":"文件或目录"}]}
        """)
    let answer = try await request.generate(using: generator)
    let proposals = try ProjectProposal.decode(answer, current: draft.values, source: source)
    for item in proposals where item.previous == nil { item.adopt(in: &draft.values, source: source) }
    let saved = try await workspace.save(draft)
    let reopened = try Composition.assemble(Composition.builtins, file: file)
    for term in ["短片", "海岸旅行", "海风", "逐浪", "专业剪辑"] {
        #expect(try await reopened.search(term) == [saved])
    }
    #expect(saved.values["goal"] == "我的交付目标")
    #expect(saved.values.projectProperties.map(\.value) == ["手动修订", "专业剪辑"])
    #expect(saved.values.projectSources["summary"] == source)
    var choices = ProjectProperty(name: "版本", value: "中文、英文", kind: .choices)
    choices.options = "英文、中文、日文"
    try choices.validate()
    choices.kind = .option
    #expect(throws: WorkspaceError.self) { try choices.validate() }
    var bad = Draft(editing: saved)
    bad.values.projectProperties.append(ProjectProperty(name: "帧率", value: "未知", kind: .number))
    let invalid = bad
    await #expect(throws: WorkspaceError.self) { try await reopened.save(invalid) }
    #expect(try await reopened.search("短片") == [saved])
}

@Test func projectTopicsSuggestBothWaysAndRespectRejections() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, providers: [])
    var values = ["name": "电影甲", "aliases": "海岸线", "tags": "Premiere"]
    values.projectProperties = [ProjectProperty(name: "素材", value: "无人机")]
    let task = try await workspace.save(Draft(new: "tasks", values: ["title": "检查 Premiere 导出"]))
    let note = try await workspace.save(Draft(new: "notes", values: ["body": "无人机 补拍"]))
    let link = try await workspace.save(workspace.quickDraft("https://example.org/ 海岸线 调色"))
    let project = try await workspace.save(Draft(new: "projects", values: values))
    #expect(!link.needsWebWork)
    #expect(link.values["thought"] == "海岸线 调色")
    #expect(try await ProjectSuggestion.inbox([link], projects: [project])[link.id] != nil)
    let all = try await workspace.projectSuggestions(for: project)
    #expect(Set(all.map(\.id)) == [note.id, task.id, link.id])
    #expect(try await ProjectSuggestion.inbox([note], projects: [project])[note.id]?.project == project)
    for item in all { try await workspace.respond(to: item, accept: item.id != note.id) }
    #expect(try await workspace.projectSuggestions(for: project).isEmpty)
    let records = try await workspace.search("", project: .project(project.id.key))
    #expect(Set(records.map(\.id)) == [project.id, link.id, task.id])
    let declined = try #require(try await workspace.list("notes", query: "").first)
    #expect(declined.rejectedProjects == [project.id.key])
    #expect(try await ProjectSuggestion.inbox([declined], projects: [project])[declined.id] == nil)
}

@Test func toolReportIsScopedAtomicAndVisibleOnBoardsAfterRestart() async throws {
    let root = try projectFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "reports.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let other = try Composition.assemble(Composition.builtins, file: file)
    let path = root.path
    let original = try await workspace.save(Draft(new: "projects", values: ["name": "样片", "path": path]))
    await #expect(throws: WorkspaceError.self) { try await Composition.exchange(in: other, at: path) }
    var draft = Draft(editing: original)
    draft.values["projectAccess"] = "1"
    let project = try await workspace.save(draft)
    let task = try await workspace.save(Draft(new: "tasks", values: ["title": "校色", "projectID": project.id.key.uuidString]))
    let foreign = try await workspace.save(Draft(new: "tasks", values: ["title": "无关任务"]))
    let raw = try await Composition.exchange(in: other, at: path)
    let snapshot = try JSONDecoder().decode(ProjectSnapshot.self, from: raw)
    #expect(snapshot.tasks.map(\.id) == [task.id.key])
    #expect(!String(decoding: raw, as: UTF8.self).contains(root.lastPathComponent))
    func report(_ id: UUID, _ progress: Int = 70) -> Data {
        Data("""
            {"id":"\(project.id.key)","revision":\(project.revision),"actor":"dsh","last":"已剪粗稿","next":"精修字幕",
            "projectStage":"进行中","properties":{"导出规格":"竖屏"},"tasks":[
            {"id":"\(id)","revision":1,"stage":"已完成"},{"title":"\(progress < 0 ? "" : "补拍")","stage":"进行中","progress":70}]}
            """.utf8)
    }
    await #expect(throws: WorkspaceError.conflict) { try await Composition.exchange(in: other, at: path, report: report(foreign.id.key)) }
    await #expect(throws: WorkspaceError.self) { try await Composition.exchange(in: other, at: path, report: report(task.id.key, -1)) }
    #expect(try await workspace.project(at: path) == project)
    #expect(try await workspace.search("已剪粗稿").isEmpty)
    #expect(try await workspace.search("校色") == [task])
    let source = try #require(workspace.feature(.projects)?.reader as? any ProgressReading)
    #expect(try await source.history(for: project.id, limit: 10).isEmpty)
    _ = try await Composition.exchange(in: other, at: path, report: report(task.id.key))
    await #expect(throws: WorkspaceError.conflict) { try await Composition.exchange(in: workspace, at: path, report: report(task.id.key)) }
    let next = try Composition.assemble(Composition.builtins, file: file)
    let current = try #require(try await next.project(at: path))
    #expect(current.values["reporter"] == "dsh" && current.values["last"] == "已剪粗稿" && current.projectStage == .active)
    #expect(try await next.search("竖屏") == [current])
    let board = try await next.list("board", query: "")
    #expect(board.first { $0.id == task.id }?.values["completedBy"] == "dsh")
    #expect(board.first { $0.title == "补拍" }?.taskProgress == 70)
    let events = try #require(next.feature(.projects)?.reader as? any BoardEventReading)
    let detail = try #require(try await events.events(for: current.id.key, limit: 5).first?.text)
    #expect(detail.contains("dsh") && detail.contains("补拍 → 进行中 70%") && detail.contains("导出规格"))
    #expect(current.toolInstructions(actor: "dsh").contains(current.id.key.uuidString))
    #expect(try await source.history(for: project.id, limit: 10).map(\.last) == ["已剪粗稿"])
    var revoke = Draft(editing: current)
    revoke.values["projectAccess"] = nil
    _ = try await next.save(revoke)
    await #expect(throws: WorkspaceError.self) { try await Composition.exchange(in: workspace, at: path) }
}

@Test func nestedProjectPermissionsAndTrashRestoreRespectDirectoryOwnership() async throws {
    let root = try projectFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let child = root.appending(path: "预告片")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    let shared = try await workspace.save(Draft(new: "projects", values: [
        "name": "公开项目", "path": root.path, "projectAccess": "1"
    ]))
    let personal = try await workspace.save(Draft(new: "projects", values: ["name": "个人项目", "path": child.path]))
    await #expect(throws: WorkspaceError.self) { try await Composition.exchange(in: workspace, at: child.path) }
    let removed = try await workspace.moveToTrash([personal])
    let context = try await Composition.exchange(in: workspace, at: child.path)
    #expect(try JSONDecoder().decode(ProjectSnapshot.self, from: context).id == shared.id.key)
    var edited = Draft(editing: shared)
    edited.values.additionalRoots = [child.path]
    let moved = try await workspace.save(edited)
    await #expect(throws: WorkspaceError.self) { try await workspace.restoreFromTrash(removed) }
    #expect(try await workspace.project(at: child.path, exact: true) == moved)
    #expect(try await workspace.search("个人项目").isEmpty)
    var reset = Draft(editing: moved)
    reset.values.additionalRoots = []
    _ = try await workspace.save(reset)
    let restored = try await workspace.restoreFromTrash(removed)
    #expect(restored.first?.id == personal.id)
    await #expect(throws: WorkspaceError.self) { try await Composition.exchange(in: workspace, at: child.path) }
}

@Test func competingReportsPreserveManualFieldsAndCommitOnlyOneBoardChange() async throws {
    let root = try projectFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "concurrency.sqlite")
    let first = try Composition.assemble(Composition.builtins, file: file)
    let second = try Composition.assemble(Composition.builtins, file: file)
    var fields = ["name": "多人剪辑", "path": root.path, "projectAccess": "1"]
    fields.projectProperties = [ProjectProperty(name: "成片", value: "竖屏"),
                                ProjectProperty(name: "本地目录", value: root.path, kind: .file)]
    let project = try await first.save(Draft(new: "projects", values: fields))
    let data = try await Composition.exchange(in: first, at: root.path)
    #expect(try JSONDecoder().decode(ProjectSnapshot.self, from: data).properties.map(\.name) == ["成片"])
    let manual = Data("""
        {"id":"\(project.id.key)","revision":1,"actor":"dsh","properties":{"成片":"横屏"}}
        """.utf8)
    await #expect(throws: WorkspaceError.self) { try await Composition.exchange(in: second, at: root.path, report: manual) }
    func submit(_ actor: String, in workspace: Workspace) -> Task<Data, Error> {
        let update = Data("""
            {"id":"\(project.id.key)","revision":1,"actor":"\(actor)","tasks":[{"title":"校色","stage":"进行中"}]}
            """.utf8)
        return Task { try await Composition.exchange(in: workspace, at: root.path, report: update) }
    }
    let a = submit("Codex", in: first)
    let b = submit("agy", in: second)
    let results = await [a.result, b.result]
    let failures = results.compactMap { result -> WorkspaceError? in
        guard case .failure(let error) = result else { return nil }
        return error as? WorkspaceError
    }
    #expect(failures == [.conflict])
    let result = try #require(try await first.project(at: root.path))
    #expect(result.revision == 2 && result.values.projectProperties.first?.value == "竖屏")
    let tasks = try await first.list("tasks", query: "校色")
    #expect(tasks.count == 1 && tasks.first?.values["reportedBy"] == result.values["reporter"])
}
